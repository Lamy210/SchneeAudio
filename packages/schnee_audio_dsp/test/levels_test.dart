import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Fixture basis: exact binary fractions (0.5, 0.25) so peak/RMS/dBFS
// expectations are closed-form: 20*log10(0.5) = -6.020599913278624.

AudioFrame int16Frame(List<int> samples, {int ch = 1}) {
  final data = Uint8List(samples.length * 2);
  final v = ByteData.view(data.buffer);
  for (var i = 0; i < samples.length; i++) {
    v.setInt16(i * 2, samples[i], Endian.little);
  }
  return AudioFrame(
    format: AudioFormat(
        sampleRate: 48000,
        channelCount: ch,
        sampleFormat: SampleFormat.pcmInt16,
        streamId: 'mic',
        formatRevision: 1),
    startPosition: 0,
    data: data,
    sampleCount: samples.length ~/ ch,
  );
}

List<int> readInt16(TypedData data) {
  final v = ByteData.view(data.buffer, data.offsetInBytes, data.lengthInBytes);
  return [
    for (var i = 0; i < data.lengthInBytes ~/ 2; i++)
      v.getInt16(i * 2, Endian.little)
  ];
}

void main() {
  group('measureLevels', () {
    test('peak/RMS/dBFS for exact values', () {
      // samples: 0.5, -0.5 -> peak 0.5, rms 0.5
      final m = measureLevels(int16Frame([16384, -16384]));
      expect(m.peak, 0.5);
      expect(m.rms, 0.5);
      expect(m.peakDbfs, closeTo(-6.020599913278624, 1e-9));
      expect(m.rmsDbfs, closeTo(20 * math.log(0.5) / math.ln10, 1e-12));
    });

    test('silence floors at -200 dBFS, never -infinity', () {
      final m = measureLevels(int16Frame([0, 0, 0]));
      expect(m.peak, 0.0);
      expect(m.rms, 0.0);
      expect(m.peakDbfs, dbfsFloor);
      expect(m.rmsDbfs, dbfsFloor);
    });

    test('empty frame measures as silence', () {
      final m = measureLevels(int16Frame([]));
      expect(m.rmsDbfs, dbfsFloor);
    });

    test('per-channel peaks are independent', () {
      // stereo frames: (16384, 8192), (-8192, 4096)
      final peaks =
          measureChannelPeaks(int16Frame([16384, 8192, -8192, 4096], ch: 2));
      expect(peaks, [0.5, 0.25]);
    });

    test('NaN float input is rejected', () {
      final data = Uint8List(4);
      ByteData.view(data.buffer).setFloat32(0, double.nan, Endian.little);
      final frame = AudioFrame(
        format: AudioFormat(
            sampleRate: 48000,
            channelCount: 1,
            sampleFormat: SampleFormat.pcmFloat32,
            streamId: 'mic',
            formatRevision: 1),
        startPosition: 0,
        data: data,
        sampleCount: 1,
      );
      expect(() => measureLevels(frame), throwsA(isA<FormatMismatchError>()));
    });
  });

  group('applyGain', () {
    test('gain 2.0 on 0.25 -> 0.5 without clipping', () {
      final result = applyGain(int16Frame([8192]), 2.0);
      expect(result.clipping.hasClipping, isFalse);
      expect(result.clipping.clippedSampleCount, 0);
      expect(result.clipping.firstClippingPosition, isNull);
      expect(result.frame.format.formatRevision, 1,
          reason: 'gain is not a format change');
      expect(readInt16(result.frame.data), [16384]);
    });

    test('gain 4.0 clips with count, excess and first position', () {
      // 0.5 * 4 = 2.0 -> clamped to 1.0, excess 1.0, position 1 (2nd frame)
      final result = applyGain(int16Frame([8192, 16384]), 4.0);
      expect(result.clipping.clippedSampleCount, 1);
      expect(result.clipping.maxExcess, 1.0);
      expect(result.clipping.firstClippingPosition, 1);
      // 0.25*4 = 1.0 encodes to 32767 without clipping; 0.5*4 = 2.0
      // saturates to 1.0 -> also 32767, but counted as clipped above.
      expect(readInt16(result.frame.data), [32767, 32767]);
    });

    test('negative overflow clips symmetrically', () {
      final result = applyGain(int16Frame([-16384]), 4.0);
      expect(result.clipping.clippedSampleCount, 1);
      expect(result.clipping.maxExcess, 1.0);
      expect(readInt16(result.frame.data), [-32768]);
    });

    test('non-finite gain is an ArgumentError', () {
      expect(() => applyGain(int16Frame([1]), double.nan), throwsArgumentError);
      expect(() => applyGain(int16Frame([1]), double.infinity),
          throwsArgumentError);
    });

    test('gain 1.0 preserves exact samples and never clips', () {
      final result = applyGain(int16Frame([-32768, 0, 16384]), 1.0);
      expect(result.clipping.clippedSampleCount, 0);
      expect(readInt16(result.frame.data), [-32768, 0, 16384]);
    });
  });
}
