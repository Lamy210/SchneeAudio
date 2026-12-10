import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Rigorous streaming verification for the Pure Dart resampler:
// flush accounting, exact latency, chunk-equivalence over all P0
// rate pairs (incl. 44.1kHz), bounded history, and seeded fuzz.

class Lcg {
  int _state;
  Lcg(this._state);
  int next() {
    _state = (_state * 6364136223846793005 + 1442695040888963407) &
        0x7FFFFFFFFFFFFFFF;
    return _state;
  }

  int nextInt(int bound) => next() % bound;
}

Float32List randomSignal(Lcg rng, int n) => Float32List.fromList([
      for (var i = 0; i < n; i++) (rng.nextInt(2000001) / 1000000) - 1.0,
    ]);

List<Float32List> chunked(
    PolyphaseResamplerStream stream, Float32List input, Lcg rng) {
  final parts = <Float32List>[];
  var pos = 0;
  while (pos < input.length) {
    final take = 1 + rng.nextInt(4096);
    final end = math.min(input.length, pos + take);
    parts.add(stream.process(Float32List.sublistView(input, pos, end)));
    pos = end;
  }
  parts.add(stream.flush());
  return parts;
}

const ratePairs = <(int, int)>[
  (48000, 16000),
  (16000, 48000),
  (48000, 24000),
  (24000, 48000),
  (16000, 24000),
  (24000, 16000),
  (44100, 48000),
  (48000, 44100),
  (44100, 16000),
  (16000, 44100),
  (44100, 24000),
  (24000, 44100),
];

void main() {
  group('streaming equivalence (all P0 pairs incl 44.1k)', () {
    for (final (inRate, outRate) in ratePairs) {
      test('$inRate -> $outRate chunked == offline, exact count', () {
        final rng = Lcg(inRate * 31 + outRate);
        final input = randomSignal(rng, 5000);
        final offline = resampleFloat32WindowedSinc(input, inRate, outRate);
        final stream =
            PolyphaseResamplerStream(inRate: inRate, outRate: outRate);
        final joined = Float32List.fromList([
          for (final p in chunked(stream, input, Lcg(99))) ...p,
        ]);
        expect(joined.length, offline.length);
        expect(joined.length, resampledSampleCount(5000, inRate, outRate));
        for (var i = 0; i < joined.length; i++) {
          expect(joined[i], offline[i], reason: 'sample $i');
        }
        // Cache bound: distinct phases = outRate/gcd(in,out).
        var a = inRate, b = outRate;
        while (b != 0) {
          final t = a % b;
          a = b;
          b = t;
        }
        expect(stream.cachedPhaseCount, lessThanOrEqualTo(outRate ~/ a));
      });
    }
  });

  group('flush accounting', () {
    test('total after flush == floor(totalIn*out/in) for lengths 0..130', () {
      for (final (inRate, outRate) in [
        (48000, 16000),
        (44100, 48000),
        (16000, 44100)
      ]) {
        for (var len = 0; len <= 130; len++) {
          final stream =
              PolyphaseResamplerStream(inRate: inRate, outRate: outRate);
          final input = Float32List.fromList(
              [for (var i = 0; i < len; i++) (i % 7) * 0.1]);
          final a = stream.process(input);
          final b = stream.flush();
          expect(
              a.length + b.length, resampledSampleCount(len, inRate, outRate),
              reason: 'len=$len $inRate->$outRate');
          expect(stream.totalOutputSamples, a.length + b.length);
        }
      }
    });

    test('exact first-output latency (sample-by-sample feed)', () {
      final stream = PolyphaseResamplerStream(inRate: 48000, outRate: 16000);
      expect(stream.latencyInputSamples, 97,
          reason: 'ZC=32, scale=1/3 -> halfWidth=96 -> floor+1');
      var firstAt = -1;
      for (var i = 1; i <= 200 && firstAt < 0; i++) {
        final out = stream.process(Float32List.fromList([0.25]));
        if (out.isNotEmpty) firstAt = i;
      }
      expect(firstAt, 97);
      stream.flush();
    });
  });

  group('bounded history on long streams', () {
    test('200k samples chunked == offline and history stays bounded', () {
      final rng = Lcg(4242);
      final input = randomSignal(rng, 200000);
      final offline = resampleFloat32WindowedSinc(input, 44100, 48000);
      final stream = PolyphaseResamplerStream(inRate: 44100, outRate: 48000);
      final joined = <double>[];
      var pos = 0;
      var peakBuffered = 0;
      while (pos < input.length) {
        final end = math.min(input.length, pos + 512);
        joined.addAll(stream.process(Float32List.sublistView(input, pos, end)));
        if (stream.bufferedInputSamples > peakBuffered) {
          peakBuffered = stream.bufferedInputSamples;
        }
        pos = end;
      }
      joined.addAll(stream.flush());
      expect(joined.length, offline.length);
      // Full comparison (not sparse sampling): compaction must not
      // change any output sample across the 65536 threshold.
      for (var i = 0; i < joined.length; i++) {
        expect(joined[i], offline[i], reason: 'sample $i after compaction');
      }
      expect(peakBuffered, lessThan(70000),
          reason: 'peak history stays bounded during the stream '
              '(compaction threshold 65536 + kernel/chunk slack), '
              'got $peakBuffered');
      expect(stream.bufferedInputSamples, lessThan(70000));
    });
  });

  group('fuzz: random signals/rates/chunkings stay finite and counted', () {
    test('500 seeded cases', () {
      final rng = Lcg(31337);
      const rates = [16000, 24000, 44100, 48000];
      for (var iter = 0; iter < 500; iter++) {
        final inRate = rates[rng.nextInt(4)];
        final outRate = rates[rng.nextInt(4)];
        final len = rng.nextInt(3000);
        // Include occasional huge magnitudes.
        final input = Float32List.fromList([
          for (var i = 0; i < len; i++)
            (rng.nextInt(2000001) / 1000000 - 1) *
                (rng.nextInt(20) == 0 ? 1e20 : 1.0),
        ]);
        final stream =
            PolyphaseResamplerStream(inRate: inRate, outRate: outRate);
        final parts = chunked(stream, input, Lcg(iter + 1));
        var total = 0;
        for (final part in parts) {
          total += part.length;
          for (final v in part) {
            expect(v.isFinite, isTrue, reason: 'iter $iter must stay finite');
          }
        }
        expect(total, resampledSampleCount(len, inRate, outRate),
            reason: 'iter $iter count');
      }
    });
  });

  group('44.1kHz analytic checks', () {
    test('440 Hz preserved 44100 -> 48000 and 48000 -> 44100', () {
      Float32List sine(int rate, double f) => Float32List.fromList([
            for (var i = 0; i < rate; i++)
              0.8 * math.sin(2 * math.pi * f * i / rate),
          ]);
      double ampAt(Float32List x, int rate, double f) {
        var re = 0.0, im = 0.0;
        for (var i = 4000; i < x.length - 4000; i++) {
          final w = 2 * math.pi * f * i / rate;
          re += x[i] * math.cos(w);
          im -= x[i] * math.sin(w);
        }
        final n = x.length - 8000;
        return 2 * math.sqrt(re * re + im * im) / n;
      }

      final up = resampleFloat32WindowedSinc(sine(44100, 440), 44100, 48000);
      expect(ampAt(up, 48000, 440), closeTo(0.8, 0.02));
      final down = resampleFloat32WindowedSinc(sine(48000, 440), 48000, 44100);
      expect(ampAt(down, 44100, 440), closeTo(0.8, 0.02));
    });

    test('19 kHz tone suppressed when 44100 -> 16000 (alias to 3 kHz)', () {
      final input = Float32List.fromList([
        for (var i = 0; i < 22050; i++)
          math.sin(2 * math.pi * 19000 * i / 44100),
      ]);
      final out = resampleFloat32WindowedSinc(input, 44100, 16000);
      var re = 0.0, im = 0.0;
      const from = 500, to = 7500;
      for (var i = from; i < to && i < out.length; i++) {
        final w = 2 * math.pi * 3000 * i / 16000;
        re += out[i] * math.cos(w);
        im -= out[i] * math.sin(w);
      }
      final aliasAmp = 2 * math.sqrt(re * re + im * im) / (to - from);
      expect(aliasAmp, lessThan(0.001),
          reason: 'alias amp $aliasAmp (G2 -50dB spec, tightened)');
    });
  });

  group('latency exactness across all pairs', () {
    test('first output appears exactly at latencyInputSamples fed', () {
      for (final (inRate, outRate) in ratePairs) {
        final stream =
            PolyphaseResamplerStream(inRate: inRate, outRate: outRate);
        var firstAt = -1;
        for (var i = 1; i <= 5000 && firstAt < 0; i++) {
          if (stream.process(Float32List.fromList([0.1])).isNotEmpty) {
            firstAt = i;
          }
        }
        expect(firstAt, stream.latencyInputSamples,
            reason: '$inRate -> $outRate');
        stream.flush();
      }
      // Identity rate streaming is a fast path: exact copies with
      // latency 1 (no kernel delay), matching offline identity.
      final idStream = PolyphaseResamplerStream(inRate: 48000, outRate: 48000);
      var firstAtId = -1;
      for (var i = 1; i <= 200 && firstAtId < 0; i++) {
        if (idStream.process(Float32List.fromList([0.1])).isNotEmpty) {
          firstAtId = i;
        }
      }
      expect(firstAtId, idStream.latencyInputSamples);
      idStream.flush();
    });
  });

  group('short-input edge gain characterization', () {
    test('alternating pattern amplification stays bounded (< 4x)', () {
      final input = Float32List.fromList([
        for (var i = 0; i < 23; i++) i.isEven ? 1.0 : -1.0,
      ]);
      final out = resampleFloat32WindowedSinc(input, 16000, 48000);
      var peak = 0.0;
      for (final v in out) {
        if (v.abs() > peak) peak = v.abs();
      }
      expect(peak, lessThan(4.0),
          reason: 'edge renormalization gain is documented, got $peak');
      expect(peak, greaterThan(1.0),
          reason: 'the amplification phenomenon must remain visible');
    });
  });

  group('DC preservation and saturation', () {
    test('DC is preserved at stream ends for all rate pairs', () {
      for (final (inRate, outRate) in ratePairs) {
        final input = Float32List(inRate)..setAll(0, List.filled(inRate, 0.25));
        final out = resampleFloat32WindowedSinc(input, inRate, outRate);
        for (final v in out) {
          expect(v, closeTo(0.25, 1e-6),
              reason: '$inRate -> $outRate DC droop at edges');
        }
      }
    });

    test('cache size is bounded by outRate/gcd BEFORE flush', () {
      final stream = PolyphaseResamplerStream(inRate: 16000, outRate: 44100);
      stream.process(Float32List(16000));
      // 44100/gcd(16000,44100)=44100/100=441 phases.
      expect(stream.cachedPhaseCount, 441);
      stream.flush();
      expect(stream.cachedPhaseCount, 0, reason: 'cache released on flush');
      expect(stream.bufferedInputSamples, 0);
    });

    test('near-max finite inputs saturate instead of overflowing', () {
      final input = Float32List.fromList([
        for (var i = 0; i < 2000; i++) i.isEven ? 3.0e38 : -3.0e38,
      ]);
      final out = resampleFloat32WindowedSinc(input, 16000, 48000);
      for (final v in out) {
        expect(v.isFinite, isTrue);
        expect(v.abs(), lessThanOrEqualTo(3.4028235e38));
      }
    });
  });
}
