import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Fixture basis: floor(input * outRate / inRate) with exact integer
// arithmetic (dsp-pipeline.md Section 1.2). All expectations below are
// hand-computed divisions.

void main() {
  group('resampledSampleCount', () {
    test('exact ratio conversions', () {
      expect(resampledSampleCount(48000, 48000, 16000), 16000);
      expect(resampledSampleCount(16000, 16000, 48000), 48000);
      expect(resampledSampleCount(24000, 24000, 16000), 16000);
      expect(resampledSampleCount(16000, 16000, 24000), 24000);
      expect(resampledSampleCount(1000, 48000, 24000), 500);
      expect(resampledSampleCount(0, 48000, 16000), 0);
      expect(resampledSampleCount(777, 24000, 24000), 777);
    });

    test('floor rule on non-divisible lengths', () {
      // floor(100 * 16000 / 48000) = floor(33.33) = 33
      expect(resampledSampleCount(100, 48000, 16000), 33);
      // floor(1 * 16000 / 48000) = 0
      expect(resampledSampleCount(1, 48000, 16000), 0);
      // floor(2 * 24000 / 16000) = 3
      expect(resampledSampleCount(2, 16000, 24000), 3);
      // floor(3 * 16000 / 48000) = 1
      expect(resampledSampleCount(3, 48000, 16000), 1);
    });

    test('unsupported rates are rejected (22050/8000 not in P0 set)', () {
      expect(() => resampledSampleCount(100, 22050, 16000),
          throwsA(isA<FormatMismatchError>()));
      expect(() => resampledSampleCount(100, 16000, 22050),
          throwsA(isA<FormatMismatchError>()));
      expect(() => resampledSampleCount(100, 8000, 16000),
          throwsA(isA<FormatMismatchError>()));
    });

    test('negative lengths are rejected', () {
      expect(() => resampledSampleCount(-1, 48000, 16000), throwsArgumentError);
    });
  });

  group('convertSamplePosition', () {
    test('floor conversion between clocks', () {
      expect(convertSamplePosition(48000, 48000, 16000), 16000);
      expect(convertSamplePosition(47999, 48000, 16000), 15999); // floor
      expect(convertSamplePosition(1, 16000, 48000), 3);
      expect(convertSamplePosition(0, 48000, 16000), 0);
    });

    test('unsupported rates and negative positions are rejected', () {
      expect(() => convertSamplePosition(10, 22050, 16000),
          throwsA(isA<FormatMismatchError>()));
      expect(
          () => convertSamplePosition(-5, 48000, 16000), throwsArgumentError);
    });
  });

  test('supportedSampleRates is exactly the P0 trio', () {
    expect(supportedSampleRates, [16000, 24000, 48000]);
    expect(isSupportedSampleRate(24000), isTrue);
    expect(isSupportedSampleRate(44100), isFalse,
        reason: '44100 is a resample rate, not a WAV-subset rate');
    expect(supportedResampleRates, [16000, 24000, 44100, 48000]);
    expect(isSupportedResampleRate(44100), isTrue);
    expect(isSupportedResampleRate(22050), isFalse);
  });

  test('44100 conversions follow the exact floor rule', () {
    expect(resampledSampleCount(441, 44100, 48000), 480);
    expect(resampledSampleCount(480, 48000, 44100), 441);
    expect(resampledSampleCount(441, 44100, 16000), 160);
    expect(resampledSampleCount(160, 16000, 44100), 441);
    expect(resampledSampleCount(44100, 44100, 24000), 24000);
    expect(convertSamplePosition(44100, 44100, 48000), 48000);
  });
}
