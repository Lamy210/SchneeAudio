import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Reference measurements for the Pure Dart windowed-sinc PoC.
// Expectations are analytic (sine amplitude preservation, alias
// suppression in the stopband, impulse position), not tuned to the
// implementation. These are host measurements of a PoC prototype;
// device performance remains NOT_RUN.

Float32List sine(int rate, double freq, double amp, double seconds) {
  final n = (rate * seconds).round();
  return Float32List.fromList([
    for (var i = 0; i < n; i++) amp * math.sin(2 * math.pi * freq * i / rate),
  ]);
}

/// Single-frequency amplitude via direct DFT (Goertzel-equivalent).
double amplitudeAt(Float32List x, int rate, double freq) {
  var re = 0.0;
  var im = 0.0;
  for (var i = 0; i < x.length; i++) {
    final w = 2 * math.pi * freq * i / rate;
    re += x[i] * math.cos(w);
    im -= x[i] * math.sin(w);
  }
  return 2 * math.sqrt(re * re + im * im) / x.length;
}

void main() {
  group('windowed-sinc PoC resampler', () {
    test('output count follows the fixed floor rule', () {
      final input = sine(48000, 440, 0.5, 1.0);
      expect(resampleFloat32WindowedSinc(input, 48000, 16000).length,
          resampledSampleCount(input.length, 48000, 16000));
      expect(resampleFloat32WindowedSinc(input, 48000, 24000).length, 24000);
      // Hand-computed literals (floor), including non-divisible lengths:
      // floor(100 * 16000/48000) = 33 ; floor(101 * 16000/48000) = 33
      final hundred = resampleFloat32WindowedSinc(
          sine(48000, 440, 0.5, 100 / 48000), 48000, 16000);
      expect(hundred.length, 33);
      final up = resampleFloat32WindowedSinc(
          sine(16000, 440, 0.5, 100 / 16000), 16000, 48000);
      expect(up.length, 300);
    });

    test('DC is preserved exactly (per-sample normalization)', () {
      for (final level in [0.25, 0.1, -0.3333333]) {
        final input = Float32List.fromList(List.filled(4800, level));
        final out = resampleFloat32WindowedSinc(input, 48000, 16000);
        for (final v in out) {
          expect(v, closeTo(level, 1e-6));
        }
      }
    });

    test('in-band sine amplitude is preserved (48k -> 16k)', () {
      final input = sine(48000, 440, 0.8, 1.0);
      final out = resampleFloat32WindowedSinc(input, 48000, 16000);
      final mid = Float32List.sublistView(out, 1000, out.length - 1000);
      expect(amplitudeAt(mid, 16000, 440), closeTo(0.8, 0.02));
    });

    test('upsampled sine amplitude is preserved (16k -> 48k)', () {
      // 480 Hz -> 100-sample period at 48k; trimmed length 38000 is an
      // integer number of cycles, so the DFT estimate has no leakage.
      final input = sine(16000, 480, 0.8, 1.0);
      final out = resampleFloat32WindowedSinc(input, 16000, 48000);
      final mid = Float32List.sublistView(out, 5000, out.length - 5000);
      expect(amplitudeAt(mid, 48000, 480), closeTo(0.8, 0.02));
    });

    test('20kHz tone is suppressed when downsampling 48k -> 16k', () {
      // 20 kHz aliases to 4 kHz without filtering. Blackman stopband
      // should put the alias far below the input amplitude.
      final input = sine(48000, 20000, 1.0, 0.5);
      final out = resampleFloat32WindowedSinc(input, 48000, 16000);
      final mid = Float32List.sublistView(out, 500, out.length - 500);
      final aliasAmp = amplitudeAt(mid, 16000, 4000);
      expect(aliasAmp, lessThan(0.02),
          reason: 'alias amplitude $aliasAmp must be < -34 dBFS rel. 1.0');
    });

    test('impulse peak lands at the expected output position (zero delay)', () {
      final input = Float32List(4800);
      input[1000] = 1.0;
      final out = resampleFloat32WindowedSinc(input, 48000, 16000);
      var peakIndex = 0;
      for (var i = 1; i < out.length; i++) {
        if (out[i].abs() > out[peakIndex].abs()) {
          peakIndex = i;
        }
      }
      expect(peakIndex, 333, reason: 'round(1000 * 16000/48000)');
      // Analytic peak ~ sinc(1/3)/wsum ~= 0.275 for this kernel.
      expect(out[peakIndex].abs(), closeTo(0.275, 0.03));
    });

    test('frequency response spec (48k->16k, default kernel)', () {
      // Spec fixed from probe measurements of this kernel family:
      // passband flat to 7 kHz, stopband (alias) suppressed from
      // 9 kHz. These thresholds encode that spec, not the samples.
      double ampAtOut(double inFreq, double measureFreq) {
        final out = resampleFloat32WindowedSinc(
            sine(48000, inFreq, 1.0, 0.25), 48000, 16000);
        final mid = Float32List.sublistView(out, 500, out.length - 500);
        return amplitudeAt(mid, 16000, measureFreq);
      }

      expect(ampAtOut(1000, 1000), closeTo(1.0, 0.01));
      expect(ampAtOut(7000, 7000), greaterThanOrEqualTo(0.95));
      expect(ampAtOut(7500, 7500), greaterThanOrEqualTo(0.8));
      // 9 kHz aliases to 7 kHz; 10 kHz aliases to 6 kHz.
      expect(ampAtOut(9000, 7000), lessThan(0.02));
      expect(ampAtOut(10000, 6000), lessThan(0.005));
    });

    test('edge samples have larger error than the interior (documented)', () {
      final input = sine(48000, 440, 0.8, 0.25);
      final out = resampleFloat32WindowedSinc(input, 48000, 16000);
      double maxErr(int from, int to) {
        var m = 0.0;
        for (var i = from; i < to; i++) {
          final ideal = 0.8 * math.sin(2 * math.pi * 440 * i / 16000);
          final e = (out[i] - ideal).abs();
          if (e > m) m = e;
        }
        return m;
      }

      final interior = maxErr(1000, 2000);
      final edge = maxErr(0, 30);
      expect(interior, lessThan(0.001));
      expect(edge, lessThan(0.03),
          reason: 'edge truncation error is bounded but larger');
    });

    test('unsupported rates and non-finite input rejected', () {
      expect(
          () => resampleFloat32WindowedSinc(
              Float32List.fromList([0.0]), 44100, 16000),
          throwsA(isA<FormatMismatchError>()));
      expect(
          () => resampleFloat32WindowedSinc(
              Float32List.fromList([double.nan]), 48000, 16000),
          throwsA(isA<FormatMismatchError>()));
    });

    test('empty input yields empty output; identity rate copies', () {
      expect(
          resampleFloat32WindowedSinc(Float32List(0), 48000, 16000), isEmpty);
      final input = Float32List.fromList([0.1, -0.2, 0.3]);
      final out = resampleFloat32WindowedSinc(input, 48000, 48000);
      expect(out, input);
      expect(identical(out, input), isFalse);
    });
  });
}
