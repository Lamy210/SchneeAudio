import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Boundary tests for Lane 2 (additional verification).
// Functional correctness at extremes only; no device performance claims.

AudioFrame int16Frame(List<int> samples,
    {int ch = 1, int rate = 48000, SampleFormat f = SampleFormat.pcmInt16}) {
  final data = Uint8List(samples.length * 2);
  final v = ByteData.view(data.buffer);
  for (var i = 0; i < samples.length; i++) {
    v.setInt16(i * 2, samples[i], Endian.little);
  }
  return AudioFrame(
    format: AudioFormat(
        sampleRate: rate,
        channelCount: ch,
        sampleFormat: f,
        streamId: 'edge',
        formatRevision: 1),
    startPosition: 0,
    data: data,
    sampleCount: samples.length ~/ ch,
  );
}

void main() {
  group('empty frames', () {
    test('gain/levels/downmix/conversion on empty input', () {
      final empty = int16Frame([]);
      final gained = applyGain(empty, 2.0);
      expect(gained.clipping.clippedSampleCount, 0);
      expect(gained.frame.sampleCount, 0);
      expect(measureLevels(empty).rms, 0.0);
      expect(downmixToMono(int16Frame([], ch: 2)).sampleCount, 0);
      expect(
          convertSampleFormat(empty, SampleFormat.pcmFloat32).sampleCount, 0);
      expect(measureChannelPeaks(int16Frame([], ch: 2)), [0.0, 0.0]);
    });

    test('empty WAV round-trips (44-byte header only)', () {
      final wav = encodePcm16Wav(int16Frame([], rate: 16000));
      expect(wav.length, 44);
      final decoded = decodePcm16Wav(wav, streamId: 'edge');
      expect(decoded.sampleCount, 0);
    });
  });

  group('int24 frame conversion', () {
    test('pcmInt24 -> pcmFloat32 exact values', () {
      // 4194304 = 0x400000 -> [00,00,40]; -8388608 -> [00,00,80]
      final frame = AudioFrame(
        format: AudioFormat(
            sampleRate: 48000,
            channelCount: 1,
            sampleFormat: SampleFormat.pcmInt24,
            streamId: 'edge',
            formatRevision: 1),
        startPosition: 0,
        data: Uint8List.fromList([0x00, 0x00, 0x40, 0x00, 0x00, 0x80]),
        sampleCount: 2,
      );
      final out = convertSampleFormat(frame, SampleFormat.pcmFloat32);
      final v = ByteData.view(out.data.buffer);
      expect(v.getFloat32(0, Endian.little), 0.5);
      expect(v.getFloat32(4, Endian.little), -1.0);
    });
  });

  group('large counts (exact integer arithmetic)', () {
    test('resampledSampleCount at 1e12 samples', () {
      // floor(1e12 * 16000 / 48000) = floor(1e12/3) = 333333333333
      expect(resampledSampleCount(1000000000000, 48000, 16000), 333333333333);
    });

    test('gain does not clip at exactly full scale * 1.0', () {
      final r = applyGain(int16Frame([-32768, 16384]), 1.0);
      expect(r.clipping.clippedSampleCount, 0);
    });
  });

  group('AudioProcessor adapters', () {
    test('gain processor honours cancellation token and dispose', () async {
      final token = SimpleCancellationToken();
      final processor = GainProcessor(2.0);
      final frame = int16Frame([8192]);
      final out = await processor.process(frame, token);
      expect(out.sampleCount, 1);

      token.cancel();
      await expectLater(
          processor.process(frame, token), throwsA(isA<CancellationError>()));

      await processor.dispose();
      final fresh = SimpleCancellationToken();
      await expectLater(processor.process(frame, fresh), throwsStateError);
      await expectLater(processor.flush(), throwsStateError);
    });

    test('conversion processor rejects bad gain-style config and converts',
        () async {
      final processor =
          SampleFormatConversionProcessor(SampleFormat.pcmFloat32);
      final out = await processor.process(
          int16Frame([16384]), SimpleCancellationToken());
      expect(out.format.sampleFormat, SampleFormat.pcmFloat32);
      // Same-format float identity still rejects NaN (DSP-2).
      final nanData = Uint8List(4);
      ByteData.view(nanData.buffer).setFloat32(0, double.nan, Endian.little);
      final nanFrame = AudioFrame(
        format: AudioFormat(
            sampleRate: 48000,
            channelCount: 1,
            sampleFormat: SampleFormat.pcmFloat32,
            streamId: 'edge',
            formatRevision: 1),
        startPosition: 0,
        data: nanData,
        sampleCount: 1,
      );
      expect(() => convertSampleFormat(nanFrame, SampleFormat.pcmFloat32),
          throwsA(isA<FormatMismatchError>()));
    });
  });

  group('WAV view with nonzero buffer offset', () {
    test('decode honors offsetInBytes of the incoming view', () {
      final wav = encodePcm16Wav(int16Frame([100, -200], rate: 16000));
      final padded = Uint8List(16 + wav.length);
      padded.setRange(16, 16 + wav.length, wav);
      final view = Uint8List.view(padded.buffer, 16, wav.length);
      final decoded = decodePcm16Wav(view, streamId: 'edge');
      expect(decoded.sampleCount, 2);
      final v = ByteData.view(decoded.data.buffer, decoded.data.offsetInBytes);
      expect(v.getInt16(0, Endian.little), 100);
      expect(v.getInt16(2, Endian.little), -200);
    });
  });
}
