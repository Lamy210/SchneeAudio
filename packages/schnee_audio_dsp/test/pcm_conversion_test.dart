import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Fixture basis (dsp-pipeline.md Appendix A): expected values are
// hand-computed from the Section 2.1 formulas, using exact binary
// fractions (0.5, -1.0, ...) wherever possible so no tolerance is needed.

AudioFormat fmt({
  int rate = 48000,
  int ch = 1,
  SampleFormat f = SampleFormat.pcmInt16,
  int rev = 1,
}) =>
    AudioFormat(
        sampleRate: rate,
        channelCount: ch,
        sampleFormat: f,
        streamId: 'mic',
        formatRevision: rev);

Uint8List int16Bytes(List<int> samples) {
  final out = Uint8List(samples.length * 2);
  final v = ByteData.view(out.buffer);
  for (var i = 0; i < samples.length; i++) {
    v.setInt16(i * 2, samples[i], Endian.little);
  }
  return out;
}

List<int> readInt16(TypedData data) {
  final v = ByteData.view(data.buffer, data.offsetInBytes, data.lengthInBytes);
  return [
    for (var i = 0; i < data.lengthInBytes ~/ 2; i++)
      v.getInt16(i * 2, Endian.little)
  ];
}

AudioFrame frameOf(List<int> int16Samples,
    {int ch = 1, int start = 0, SampleFormat f = SampleFormat.pcmInt16}) {
  assert(int16Samples.length % ch == 0);
  return AudioFrame(
    format: fmt(ch: ch, f: f),
    startPosition: start,
    data: int16Bytes(int16Samples),
    sampleCount: int16Samples.length ~/ ch,
  );
}

void main() {
  group('int16 <-> float32', () {
    test('int16ToFloat32 divides by 32768', () {
      expect(int16ToFloat32(Int16List.fromList([0, 16384, -32768, -16384])),
          [0.0, 0.5, -1.0, -0.5]);
    });

    test('float32ToInt16 asymmetric saturation at the extremes', () {
      // +1.0 -> 1.0*32767 = 32767; -1.0 -> -1.0*32768 = -32768 (Sec. 2.1)
      expect(float32ToInt16(Float32List.fromList([1.0, -1.0, 2.5, -2.5])),
          [32767, -32768, 32767, -32768]);
      expect(float32ToInt16(Float32List.fromList([0.5, -0.5, 0.0])),
          [16384, -16384, 0]);
    });

    test('characterization: +full-scale loses 1 LSB by specified formula', () {
      // 32767 -> 32767/32768 -> *32767 -> 32766.0 -> 32766.
      // This is the documented Section 2.1 formula consequence.
      expect(
          float32ToInt16(int16ToFloat32(Int16List.fromList([32767]))), [32766]);
    });

    test('tie rounding: negative exact tie rounds away from zero', () {
      // -2^-16 * 32768 = -0.5 exactly -> round() half away from zero -> -1.
      // Positive side scales by 32767 (asymmetric), so +2^-16 lands just
      // below the tie (0.49998...) and rounds to 0.
      expect(float32ToInt16(Float32List.fromList([-0.5 / 32768])), [-1]);
      expect(float32ToInt16(Float32List.fromList([0.5 / 32768])), [0]);
    });

    test('round-trip is exact for binary-exact values', () {
      final samples = Int16List.fromList([-32768, -16384, 0, 16384]);
      expect(float32ToInt16(int16ToFloat32(samples)), samples);
    });

    test('NaN and Infinity are rejected, never zero-substituted', () {
      expect(() => float32ToInt16(Float32List.fromList([double.nan])),
          throwsA(isA<FormatMismatchError>()));
      expect(() => float32ToInt16(Float32List.fromList([double.infinity])),
          throwsA(isA<FormatMismatchError>()));
      expect(
          () => float32ToInt24(Float32List.fromList([double.negativeInfinity])),
          throwsA(isA<FormatMismatchError>()));
    });
  });

  group('int24', () {
    test('decode: 3-byte little-endian with sign extension', () {
      // 1 -> [01,00,00]; -1 -> [FF,FF,FF]; max 8388607 -> [FF,FF,7F];
      // min -8388608 -> [00,00,80]; 256 -> [00,01,00]
      final bytes = Uint8List.fromList([
        0x01, 0x00, 0x00, //
        0xFF, 0xFF, 0xFF,
        0xFF, 0xFF, 0x7F,
        0x00, 0x00, 0x80,
        0x00, 0x01, 0x00,
      ]);
      final floats = int24ToFloat32(bytes);
      expect(floats[0], closeTo(1 / 8388608, 1e-9));
      expect(floats[1], closeTo(-1 / 8388608, 1e-9));
      expect(floats[2], closeTo(8388607 / 8388608, 1e-9));
      expect(floats[3], -1.0);
      expect(floats[4], closeTo(256 / 8388608, 1e-9));
    });

    test('encode: asymmetric saturation to +8388607 / -8388608', () {
      final out = float32ToInt24(Float32List.fromList([1.0, -1.0, 0.5]));
      expect(out.sublist(0, 3), [0xFF, 0xFF, 0x7F]);
      expect(out.sublist(3, 6), [0x00, 0x00, 0x80]);
      // 0.5 * 8388607 = 4194303.5 -> round -> 4194304 = 0x400000
      expect(out.sublist(6, 9), [0x00, 0x00, 0x40]);
    });

    test('odd byte length is rejected', () {
      expect(() => int24ToFloat32(Uint8List.fromList([1, 2])),
          throwsA(isA<FormatMismatchError>()));
      expect(() => int24ToInt16(Uint8List.fromList([1])),
          throwsA(isA<FormatMismatchError>()));
    });

    test('int24->int16 negative values floor (arithmetic shift)', () {
      // -1 -> [FF,FF,FF] -> -1>>8 = -1 ; -255 -> [01,FF,FF] -> -1
      // -256 -> [00,FF,FF] -> -1 ; 255 -> 0
      int24ToInt16(Uint8List.fromList([0xFF, 0xFF, 0xFF]));
      expect(
          int24ToInt16(Uint8List.fromList([
            0xFF,
            0xFF,
            0xFF,
            0x01,
            0xFF,
            0xFF,
            0x00,
            0xFF,
            0xFF,
            0xFF,
            0x00,
            0x00
          ])),
          [-1, -1, -1, 0]);
    });

    test('int16<->int24 direct shifts are exact', () {
      // 1 << 8 = 256 -> [00,01,00]; -1 << 8 = -256 -> [00,FF,FF]
      expect(int16ToInt24(Int16List.fromList([1, -1, 0])),
          [0x00, 0x01, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00]);
      final back = int24ToInt16(
          Uint8List.fromList([0x00, 0x01, 0x00, 0xFF, 0xFF, 0xFF]));
      expect(back, [1, -1]);
    });
  });

  group('convertSampleFormat (AudioFrame level)', () {
    test('int16 -> float32 bumps revision, keeps stream/rate/position', () {
      final frame = frameOf([16384, -32768], start: 1000);
      final out = convertSampleFormat(frame, SampleFormat.pcmFloat32);
      expect(out.format.sampleFormat, SampleFormat.pcmFloat32);
      expect(out.format.formatRevision, 2);
      expect(out.format.streamId, 'mic');
      expect(out.format.sampleRate, 48000);
      expect(out.startPosition, 1000);
      expect(out.sampleCount, 2);

      final v = ByteData.view(out.data.buffer);
      expect(v.getFloat32(0, Endian.little), 0.5);
      expect(v.getFloat32(4, Endian.little), -1.0);
    });

    test('same-format conversion returns the identical frame', () {
      final frame = frameOf([1, 2, 3]);
      expect(
          identical(convertSampleFormat(frame, SampleFormat.pcmInt16), frame),
          isTrue);
    });

    test('NaN in a float32 frame is rejected on conversion', () {
      final bad = AudioFrame(
        format: fmt(f: SampleFormat.pcmFloat32),
        startPosition: 0,
        data: (ByteData(4)..setFloat32(0, double.nan, Endian.little))
            .buffer
            .asUint8List(),
        sampleCount: 1,
      );
      expect(
          () => convertSampleFormat(bad, SampleFormat.pcmInt16),
          throwsA(isA<FormatMismatchError>()
              .having((e) => e.streamId, 'streamId', 'mic')));
    });

    test('int24 frame -> int16 frame via shift path', () {
      final raw24 = Uint8List.fromList([0x00, 0x40, 0x00]); // 16384
      final frame = AudioFrame(
        format: fmt(f: SampleFormat.pcmInt24),
        startPosition: 0,
        data: raw24,
        sampleCount: 1,
      );
      final out = convertSampleFormat(frame, SampleFormat.pcmInt16);
      expect(readInt16(out.data), [64]); // 16384 >> 8
    });
  });

  group('downmixToMono', () {
    test('stereo int16 (L+R)/2 in float space', () {
      // (16384 + -16384)/2 = 0; (16384 + 16384)/2 float 0.5 -> 16384
      final frame = frameOf([16384, -16384, 16384, 16384], ch: 2);
      final mono = downmixToMono(frame);
      expect(mono.format.channelCount, 1);
      expect(mono.format.formatRevision, 2);
      expect(readInt16(mono.data), [0, 16384]);
    });

    test('non-stereo input is rejected', () {
      expect(() => downmixToMono(frameOf([1, 2], ch: 1)),
          throwsA(isA<FormatMismatchError>()));
    });
  });
}
