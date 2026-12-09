import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Deterministic property-based tests (seeded LCG, no extra deps) and
// mutation fuzzing of the WAV decoder. Properties are stated as
// invariants over generated inputs rather than fixed examples.

class Lcg {
  int _state;
  Lcg(this._state);
  int next() {
    _state = (_state * 6364136223846793005 + 1442695040888963407) &
        0x7FFFFFFFFFFFFFFF;
    return _state;
  }

  int nextInt(int bound) => next() % bound;
  double nextDouble() => next() / 0x7FFFFFFFFFFFFFFF;
}

AudioFrame int16FrameFromList(List<int> samples,
    {int channels = 1, int rate = 16000}) {
  final data = Uint8List(samples.length * 2);
  final v = ByteData.view(data.buffer);
  for (var i = 0; i < samples.length; i++) {
    v.setInt16(i * 2, samples[i], Endian.little);
  }
  return AudioFrame(
    format: AudioFormat(
        sampleRate: rate,
        channelCount: channels,
        sampleFormat: SampleFormat.pcmInt16,
        streamId: 'prop',
        formatRevision: 1),
    startPosition: 0,
    data: data,
    sampleCount: samples.length ~/ channels,
  );
}

Uint8List validWav(List<int> samples) =>
    encodePcm16Wav(int16FrameFromList(samples));

void main() {
  group('properties: PCM conversion (seeded random)', () {
    test('float32ToInt16 is always in range and monotone non-decreasing', () {
      final rng = Lcg(42);
      var previous = -32768;
      for (var trial = 0; trial < 200; trial++) {
        final values = [
          for (var i = 0; i < 50; i++) (rng.nextDouble() * 4 - 2),
        ]..sort();
        final ints = float32ToInt16(Float32List.fromList(values));
        for (final v in ints) {
          expect(v, inInclusiveRange(-32768, 32767));
          expect(v, greaterThanOrEqualTo(previous),
              reason: 'sorted input must map to non-decreasing output');
          previous = v;
        }
        previous = -32768;
      }
    });

    test('int16 -> float -> int16 round-trip over ALL 65536 values', () {
      // Exhaustive (cheap) rather than sampled. round-trip computes
      // round(v * 32767 / 32768) = round(v - v/32768) for v >= 0:
      // exact for v <= 16384 (0.5 tie rounds away from zero to v),
      // exactly v-1 above that. Negatives scale by 32768: exact.
      for (var v = -32768; v <= 32767; v++) {
        final back = float32ToInt16(int16ToFloat32(Int16List.fromList([v])))[0];
        final expected = v < 0 ? v : (v <= 16384 ? v : v - 1);
        expect(back, expected, reason: 'round-trip of $v');
      }
    });
  });

  group('properties: WAV round-trip (seeded random)', () {
    test('random PCM16 signals survive encode->decode byte-exactly', () {
      final rng = Lcg(1234);
      for (var trial = 0; trial < 100; trial++) {
        final n = rng.nextInt(500);
        final samples = [
          for (var i = 0; i < n; i++) rng.nextInt(65536) - 32768,
        ];
        final wav = validWav(samples);
        final decoded = decodePcm16Wav(wav, streamId: 'prop');
        expect(decoded.sampleCount, n);
        expect(encodePcm16Wav(decoded), wav,
            reason: 'trial $trial must be byte-identical');
      }
    });
  });

  group('fuzz: WAV decoder never throws non-SDK errors', () {
    test(
        'mutations/truncations/garbage only yield success-gate or '
        'SchneeAudioError (3000 seeded cases, 3 formats)', () {
      final rng = Lcg(99);
      // Canonical bases across the supported format space, so the
      // success path is exercised for stereo/48k and mono/24k too,
      // not only mono/16k.
      final bases = <String, Uint8List>{
        'mono16k': validWav([100, -200, 300, -4000, 0, 32767, -32768, 5]),
        'stereo48k': encodePcm16Wav(int16FrameFromList(
            [100, -100, 200, -200, 300, -300, 400, -400],
            channels: 2, rate: 48000)),
        'mono24k': encodePcm16Wav(
            int16FrameFromList([1000, -1000, 2000, -2000], rate: 24000)),
      };
      final successByBase = <String, int>{for (final k in bases.keys) k: 0};
      var structured = 0;
      for (var iter = 0; iter < 3000; iter++) {
        final baseName = bases.keys.elementAt(rng.nextInt(bases.length));
        final base = bases[baseName]!;
        final mode = rng.nextInt(3);
        Uint8List mutated;
        if (mode == 0) {
          mutated = Uint8List.fromList(base);
          final flips = 1 + rng.nextInt(6);
          for (var f = 0; f < flips; f++) {
            mutated[rng.nextInt(mutated.length)] = rng.nextInt(256);
          }
        } else if (mode == 1) {
          final len = rng.nextInt(base.length + 1);
          mutated = Uint8List.fromList(base.sublist(0, len));
        } else {
          mutated = Uint8List.fromList(
              [for (var i = 0; i < rng.nextInt(80); i++) rng.nextInt(256)]);
        }
        try {
          final decoded = decodePcm16Wav(mutated, streamId: 'fuzz');
          successByBase[baseName] = successByBase[baseName]! + 1;
          // A decoded frame must always be re-encodable (the decoder
          // only accepts encoder-supported formats). An encode error
          // here is a decoder/encoder contract bug, not a fuzz pass.
          final Uint8List reencoded;
          try {
            reencoded = encodePcm16Wav(decoded);
          } on SchneeAudioError catch (e) {
            fail('iteration $iter: decoded frame failed to re-encode: $e');
          }
          final again = decodePcm16Wav(reencoded, streamId: 'fuzz');
          expect(again.sampleCount, decoded.sampleCount,
              reason: 'iteration $iter');
          expect(again.format.sampleRate, decoded.format.sampleRate);
          expect(again.format.channelCount, decoded.format.channelCount);
          expect((again.data as Uint8List), decoded.data);
        } on SchneeAudioError {
          structured++;
        } catch (e) {
          fail('iteration $iter (mode $mode) threw non-SDK error: $e');
        }
      }
      expect(structured, greaterThan(0));
      for (final entry in successByBase.entries) {
        expect(entry.value, greaterThan(0),
            reason: 'success path for ${entry.key} must be exercised');
      }
    });

    test('targeted header boundary mutations classify correctly', () {
      Uint8List mutated(void Function(ByteData v) edit, {int? truncateTo}) {
        final bytes = Uint8List.fromList(
            validWav([100, -200, 300, -4000, 0, 32767, -32768, 5]));
        edit(ByteData.view(bytes.buffer));
        return truncateTo == null
            ? bytes
            : Uint8List.fromList(bytes.sublist(0, truncateTo));
      }

      // Declared data size over the 2^31-1 guard -> BufferOverflowError.
      expect(
          () => decodePcm16Wav(
              mutated((v) => v.setUint32(40, 0x80000000, Endian.little)),
              streamId: 'fuzz'),
          throwsA(isA<BufferOverflowError>()));
      // 8-bit depth -> FormatMismatchError (checked before blockAlign).
      expect(
          () => decodePcm16Wav(
              mutated((v) => v.setUint16(34, 8, Endian.little)),
              streamId: 'fuzz'),
          throwsA(isA<FormatMismatchError>()));
      // Odd data size with otherwise-consistent sizes -> DataIntegrityError.
      expect(
          () => decodePcm16Wav(
              mutated((v) {
                v.setUint32(40, 7, Endian.little);
                v.setUint32(4, 36 + 7, Endian.little);
              }, truncateTo: 44 + 7),
              streamId: 'fuzz'),
          throwsA(isA<DataIntegrityError>()));
      // RIFF size off by one -> DataIntegrityError.
      expect(
          () => decodePcm16Wav(
              mutated((v) => v.setUint32(4, 36 + 16 + 1, Endian.little)),
              streamId: 'fuzz'),
          throwsA(isA<DataIntegrityError>()));
    });
  });
}
