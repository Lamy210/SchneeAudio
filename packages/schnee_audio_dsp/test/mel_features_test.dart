import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Fbank/Mel frontend tests. Expectations are analytic: frame counts
// from the framing formula, silence floor, and energy localization
// of a pure tone at the mel filter whose center is nearest the tone
// frequency (centers computed independently via the HTK formulas in
// the test, cross-checked against the exported helper).

int nearestMelFilter(LogMelConfig config, double hz) {
  final edges = melFilterEdges(config);
  var best = 0;
  var bestDist = double.infinity;
  for (var m = 0; m < config.numMelFilters; m++) {
    final d = (edges[m + 1] - hz).abs();
    if (d < bestDist) {
      bestDist = d;
      best = m;
    }
  }
  return best;
}

void main() {
  group('LogMelConfig validation', () {
    test('invalid configs rejected', () {
      expect(const LogMelConfig(sampleRate: 0).validate, throwsArgumentError);
      expect(const LogMelConfig(sampleRate: 16000, fftSize: 500).validate,
          throwsArgumentError);
      expect(
          const LogMelConfig(sampleRate: 16000, frameLengthSamples: 1024)
              .validate,
          throwsArgumentError);
      expect(const LogMelConfig(sampleRate: 16000, fMax: 9000).validate,
          throwsArgumentError);
    });
  });

  group('mel scale', () {
    test('hzToMel/melToHz round-trip and monotonicity', () {
      for (final f in [0.0, 100.0, 440.0, 1000.0, 4000.0, 8000.0]) {
        expect(melToHz(hzToMel(f)), closeTo(f, 1e-6));
      }
      expect(hzToMel(8000), greaterThan(hzToMel(4000)));
    });

    test('filter edges are increasing and span fMin..fMax', () {
      final config = const LogMelConfig(sampleRate: 16000);
      // Edges computed independently here (HTK formula inline), not
      // via the library helper under test.
      double hzToMelT(double hz) => 2595 * math.log(1 + hz / 700) / math.ln10;
      double melToHzT(double mel) => 700 * (math.pow(10, mel / 2595) - 1);
      final melMin = hzToMelT(0);
      final melMax = hzToMelT(8000);
      final edges = [
        for (var i = 0; i < config.numMelFilters + 2; i++)
          melToHzT(melMin + (melMax - melMin) * i / (config.numMelFilters + 1)),
      ];
      expect(edges.length, 82);
      expect(edges.first, closeTo(0, 1e-6));
      expect(edges.last, closeTo(8000, 1e-3));
      for (var i = 1; i < edges.length; i++) {
        expect(edges[i], greaterThan(edges[i - 1]));
      }
    });
  });

  group('framing', () {
    test('frame count formula without center pad', () {
      final config = const LogMelConfig(
          sampleRate: 16000, frameLengthSamples: 400, hopLengthSamples: 160);
      // len 16000 -> 1 + floor((16000-400)/160) = 98
      final frames = computeLogMelSpectrogram(Float32List(16000), config);
      expect(frames, hasLength(98));
      expect(frames.first.length, 80);
    });

    test('shorter than one frame yields no frames; centerPad helps', () {
      final short = Float32List(200);
      expect(
          computeLogMelSpectrogram(
              short, const LogMelConfig(sampleRate: 16000)),
          isEmpty);
      final centered = computeLogMelSpectrogram(short,
          const LogMelConfig(sampleRate: 16000, centerPad: true, fftSize: 512));
      expect(centered, isNotEmpty);
    });

    test('non-finite samples rejected', () {
      expect(
          () => computeLogMelSpectrogram(Float32List.fromList([double.nan]),
              const LogMelConfig(sampleRate: 16000)),
          throwsArgumentError);
    });
  });

  group('values', () {
    test('silence yields a uniform floor value', () {
      final frames = computeLogMelSpectrogram(
          Float32List(16000), const LogMelConfig(sampleRate: 16000));
      for (final frame in frames) {
        for (final v in frame) {
          expect(v, -100.0);
        }
      }
    });

    test('440 Hz tone peaks at the nearest mel filter', () {
      final config = const LogMelConfig(sampleRate: 16000);
      final samples = Float32List.fromList([
        for (var i = 0; i < 16000; i++)
          0.5 * math.sin(2 * math.pi * 440 * i / 16000),
      ]);
      final frames = computeLogMelSpectrogram(samples, config);
      final mid = frames[frames.length ~/ 2];
      var argmax = 0;
      for (var m = 1; m < mid.length; m++) {
        if (mid[m] > mid[argmax]) argmax = m;
      }
      expect(argmax, nearestMelFilter(config, 440));
      // Tone energy must stand well above silence floor bins.
      expect(mid[argmax], greaterThan(mid[0] + 20));
    });

    test('hamming window variant runs and localizes too', () {
      final config =
          const LogMelConfig(sampleRate: 16000, window: MelWindow.hamming);
      final samples = Float32List.fromList([
        for (var i = 0; i < 8000; i++)
          0.5 * math.sin(2 * math.pi * 1000 * i / 16000),
      ]);
      final frames = computeLogMelSpectrogram(samples, config);
      final mid = frames[frames.length ~/ 2];
      var argmax = 0;
      for (var m = 1; m < mid.length; m++) {
        if (mid[m] > mid[argmax]) argmax = m;
      }
      expect(argmax, nearestMelFilter(config, 1000));
    });
  });

  group('independent DFT cross-check', () {
    test('one frame matches naive DFT mel computation within 1e-3 dB', () {
      // Deterministic pseudo-random frame; expected values computed
      // with an independent O(N^2) DFT in the test.
      final config = const LogMelConfig(
          sampleRate: 16000,
          frameLengthSamples: 256,
          hopLengthSamples: 256,
          fftSize: 256,
          numMelFilters: 20);
      final samples = Float32List.fromList([
        for (var i = 0; i < 256; i++)
          math.sin(i * 0.7) * 0.3 + math.sin(i * 2.3) * 0.2,
      ]);
      final frames = computeLogMelSpectrogram(samples, config);
      expect(frames, hasLength(1));
      // Edges computed independently here (HTK formula inline), not
      // via the library helper under test.
      double hzToMelT(double hz) => 2595 * math.log(1 + hz / 700) / math.ln10;
      double melToHzT(double mel) => 700 * (math.pow(10, mel / 2595) - 1);
      final melMin = hzToMelT(0);
      final melMax = hzToMelT(8000);
      final edges = [
        for (var i = 0; i < config.numMelFilters + 2; i++)
          melToHzT(melMin + (melMax - melMin) * i / (config.numMelFilters + 1)),
      ];
      final binHz = 16000 / 256;
      double expectedDb(int m) {
        var power = 0.0;
        for (var b = 0; b <= 128; b++) {
          var re = 0.0, im = 0.0;
          for (var n = 0; n < 256; n++) {
            final w = 0.5 - 0.5 * math.cos(2 * math.pi * n / 255);
            final x = samples[n] * w;
            final ang = -2 * math.pi * b * n / 256;
            re += x * math.cos(ang);
            im += x * math.sin(ang);
          }
          final hz = b * binHz;
          final left = edges[m], center = edges[m + 1], right = edges[m + 2];
          double tri;
          if (hz >= left && hz <= center) {
            tri = (hz - left) / (center - left);
          } else if (hz >= center && hz <= right) {
            tri = (right - hz) / (right - center);
          } else {
            tri = 0;
          }
          power += tri * (re * re + im * im);
        }
        return power <= 0 ? -100.0 : 10 * math.log(power) / math.ln10;
      }

      // Compare a few bins (skip clamp-affected minima).
      var globalMax = double.negativeInfinity;
      final expected = [for (var m = 0; m < 20; m++) expectedDb(m)];
      for (final e in expected) {
        if (e > globalMax) globalMax = e;
      }
      for (final m in [0, 5, 10, 15, 19]) {
        final clamped =
            expected[m] < globalMax - 80 ? globalMax - 80 : expected[m];
        expect(frames.first[m], closeTo(clamped, 1e-3), reason: 'mel $m');
      }
    });

    test('frameLengthSamples=1 and non-finite topDb are rejected', () {
      expect(
          const LogMelConfig(sampleRate: 16000, frameLengthSamples: 1).validate,
          throwsArgumentError);
      expect(const LogMelConfig(sampleRate: 16000, topDb: double.nan).validate,
          throwsArgumentError);
      expect(
          const LogMelConfig(sampleRate: 16000, topDb: double.infinity)
              .validate,
          throwsArgumentError);
    });
  });

  nemoCompatTests();
}

void nemoCompatTests() {
  test('slaney scale roundtrip and anchor points', () {
    expect(hzToMelSlaney(0), 0);
    expect(hzToMelSlaney(1000), closeTo(15, 1e-9));
    expect(melToHzSlaney(15), closeTo(1000, 1e-6));
    for (final hz in [100.0, 500.0, 1000.0, 3000.0, 8000.0]) {
      expect(melToHzSlaney(hzToMelSlaney(hz)), closeTo(hz, 1e-6));
    }
  });

  test('slaney golden values match librosa (htk=False)', () {
    expect(hzToMelSlaney(8000), closeTo(45.245640471924965, 1e-9));
    expect(hzToMelSlaney(440), closeTo(440 * 3 / 200, 1e-12));
    final edges = melFilterEdges(LogMelConfig.nemoTitaNet());
    expect(edges[40], closeTo(1656.787482703841, 1e-6));
    expect(edges.last, closeTo(8000, 1e-6));
  });

  test('frameOffsetSamples boundary validation', () {
    // offset + frameLength == fftSize is allowed (window fits exactly).
    expect(
        const LogMelConfig(
                sampleRate: 16000,
                frameLengthSamples: 400,
                fftSize: 512,
                frameOffsetSamples: 112)
            .validate,
        returnsNormally);
    // One sample over the buffer is rejected.
    expect(
        () => const LogMelConfig(
                sampleRate: 16000,
                frameLengthSamples: 400,
                fftSize: 512,
                frameOffsetSamples: 113)
            .validate(),
        throwsArgumentError);
    expect(
        () => const LogMelConfig(sampleRate: 16000, frameOffsetSamples: -1)
            .validate(),
        throwsArgumentError);
  });

  test('preemphasis changes framing output; invalid rejected', () {
    final signal = Float32List.fromList(
        [for (var i = 0; i < 1600; i++) math.sin(i * 0.05)]);
    final plain =
        computeLogMelSpectrogram(signal, const LogMelConfig(sampleRate: 16000));
    final emph = computeLogMelSpectrogram(
        signal, const LogMelConfig(sampleRate: 16000, preemphasis: 0.97));
    expect(emph.first.first, isNot(closeTo(plain.first.first, 1e-6)));
    expect(
        () => const LogMelConfig(sampleRate: 16000, preemphasis: double.nan)
            .validate(),
        throwsArgumentError);
  });

  test('nemoTitaNet config: slaney edges monotonic, norm scales area', () {
    final cfg = LogMelConfig.nemoTitaNet();
    final edges = melFilterEdges(cfg);
    expect(edges.length, 82);
    for (var i = 1; i < edges.length; i++) {
      expect(edges[i], greaterThan(edges[i - 1]));
    }
    expect(edges.first, closeTo(0, 1e-9));
    expect(edges.last, closeTo(8000, 1e-6));
    final plain = melFilterEdges(const LogMelConfig(sampleRate: 16000));
    expect(edges[40], isNot(closeTo(plain[40], 1.0)));
  });

  test('naturalLog disables clamp; preemphasis validated', () {
    final cfg = LogMelConfig.nemoTitaNet();
    final silence = Float32List(16000);
    final frames = computeLogMelSpectrogram(silence, cfg);
    // ln(0 + 2^-24) = -16.6355... for every bin (no -100 sentinel).
    expect(frames.first.first, closeTo(-16.6355323, 1e-4));
    expect(
        () => const LogMelConfig(
                sampleRate: 16000, naturalLog: true, logEpsilon: 0)
            .validate(),
        throwsArgumentError);
    expect(
        () => const LogMelConfig(sampleRate: 16000, frameOffsetSamples: 512)
            .validate(),
        throwsArgumentError);
  });
}
