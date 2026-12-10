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
      expect(aliasAmp, lessThan(0.001),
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
      // ADR-010 G2: >=1.125xNyq alias <= -50dB (amp 0.00316); the
      // regression threshold is tightened to 0.001 (~-60dB) with
      // margin over the measured -75dB.
      expect(ampAtOut(9000, 7000), lessThan(0.001));
      expect(ampAtOut(10000, 6000), lessThan(0.001));
      // G1 boundary: 7200 Hz = 0.9 x Nyquist(16k) must keep amp >= 0.98.
      expect(ampAtOut(7200, 7200), greaterThanOrEqualTo(0.98));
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
              Float32List.fromList([0.0]), 22050, 16000),
          throwsA(isA<FormatMismatchError>()));
      expect(
          () => resampleFloat32WindowedSinc(
              Float32List.fromList([double.nan]), 48000, 16000),
          throwsA(isA<FormatMismatchError>()));
    });

    test('streaming chunked processing is bit-identical to offline', () {
      final input = sine(48000, 1234, 0.7, 0.5);
      final offline = resampleFloat32WindowedSinc(input, 48000, 16000);
      final stream = PolyphaseResamplerStream(inRate: 48000, outRate: 16000);
      final parts = <Float32List>[];
      var pos = 0;
      var seed = 7;
      while (pos < input.length) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        final take = 1 + seed % 977;
        final end = math.min(input.length, pos + take);
        parts.add(stream.process(Float32List.sublistView(input, pos, end)));
        pos = end;
      }
      parts.add(stream.flush());
      final joined = Float32List.fromList([
        for (final part in parts) ...part,
      ]);
      expect(joined.length, offline.length);
      for (var i = 0; i < joined.length; i++) {
        expect(joined[i], offline[i], reason: 'sample $i');
      }
      expect(stream.totalOutputSamples, offline.length);
      expect(stream.latencyInputSamples, greaterThan(0));
    });

    test('stream lifecycle: flush finalizes count and closes stream', () {
      final stream = PolyphaseResamplerStream(inRate: 48000, outRate: 16000);
      expect(stream.process(Float32List(0)), isEmpty);
      final first =
          stream.process(Float32List.fromList(List.filled(300, 0.25)));
      expect(first.length, inInclusiveRange(0, 100));
      final tail = stream.flush();
      expect(first.length + tail.length, 100,
          reason: 'floor(300 * 16000/48000) = 100 exactly');
      expect(stream.flush(), isEmpty, reason: 'second flush is empty');
      expect(() {
        stream.process(Float32List(1));
      }, throwsStateError);
      expect(stream.totalInputSamples, 300);
    });

    test('upsampling stream flush count matches floor for odd lengths', () {
      final stream = PolyphaseResamplerStream(inRate: 16000, outRate: 48000);
      stream.process(sine(16000, 440, 0.5, 101 / 16000));
      final tail = stream.flush();
      expect(stream.totalOutputSamples, 303);
      expect(tail.length, greaterThanOrEqualTo(0));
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

  group('reference implementation agreement (interior)', () {
    // Independent naive direct convolution (no cache, no streaming,
    // per-output renormalization in double precision). Interior
    // samples must agree with the optimized implementation to
    // within Float32 rounding (< 1e-6). This pins the optimization
    // equivalence that chunked==offline alone cannot prove.
    Float32List referenceResample(
        Float32List input, int inRate, int outRate, int zc) {
      final scale = math.min(1.0, outRate / inRate);
      final halfWidth = zc / scale;
      final outCount = resampledSampleCount(input.length, inRate, outRate);
      final out = Float32List(outCount);
      for (var n = 0; n < outCount; n++) {
        final t = n * inRate / outRate;
        final lo = (t - halfWidth).ceil();
        final hi = (t + halfWidth).floor();
        var acc = 0.0;
        var wsum = 0.0;
        for (var i = lo; i <= hi; i++) {
          if (i < 0 || i >= input.length) continue;
          final dx = i - t;
          final sx = scale * dx;
          final sinc =
              sx == 0.0 ? 1.0 : math.sin(math.pi * sx) / (math.pi * sx);
          final bx = dx / halfWidth;
          final win = 0.42 +
              0.5 * math.cos(math.pi * bx) +
              0.08 * math.cos(2 * math.pi * bx);
          final w = sinc * win;
          acc += input[i] * w;
          wsum += w;
        }
        out[n] = wsum == 0.0 ? 0.0 : acc / wsum;
      }
      return out;
    }

    test('interior matches naive reference within 1e-6 (two ratios)', () {
      var seed = 777;
      int rnd() {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        return seed;
      }

      for (final (inRate, outRate) in [(48000, 16000), (16000, 44100)]) {
        final input = Float32List.fromList([
          for (var i = 0; i < 5000; i++) (rnd() % 2000001) / 1000000 - 1.0,
        ]);
        final actual = resampleFloat32WindowedSinc(input, inRate, outRate);
        final reference = referenceResample(input, inRate, outRate, 32);
        expect(actual.length, reference.length);
        final halfWidth = 32 / math.min(1.0, outRate / inRate);
        final trim = (halfWidth * outRate / inRate).ceil() + 2;
        var maxDiff = 0.0;
        for (var i = trim; i < actual.length - trim; i++) {
          final d = (actual[i] - reference[i]).abs();
          if (d > maxDiff) maxDiff = d;
        }
        expect(maxDiff, lessThan(1e-6),
            reason: '$inRate -> $outRate interior max diff $maxDiff');
      }
    });
  });
}
