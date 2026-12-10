/// Comprehensive resampler metrics per rate pair (host JIT).
///
/// Usage: `dart run tool/resampler_metrics.dart [--zc=32]`
///
/// For every ordered pair of P0 rates (incl. 44.1kHz) measures:
/// - passband ripple: max |dB| deviation at 0.1..0.9 x min-Nyquist
/// - stopband/image worst suppression (down: alias of >Nyquist
///   tones; up: image tones at k*inRate +/- f)
/// - THD+N for a 440 Hz sine (residual after fundamental projection)
/// - boundary max error (first/last 200 outputs vs ideal sine)
/// - impulse delay error (peak index vs expected position)
/// - output count vs floor rule
/// Prints one JSON object per pair. Host measurements only.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

Float32List sine(int rate, double freq, int n) => Float32List.fromList([
      for (var i = 0; i < n; i++) math.sin(2 * math.pi * freq * i / rate),
    ]);

double ampAt(Float32List x, int rate, double freq, [int trim = 0]) {
  final from = trim;
  final to = x.length - trim;
  if (to <= from) return 0;
  var re = 0.0, im = 0.0;
  for (var i = from; i < to; i++) {
    final w = 2 * math.pi * freq * i / rate;
    re += x[i] * math.cos(w);
    im -= x[i] * math.sin(w);
  }
  return 2 * math.sqrt(re * re + im * im) / (to - from);
}

double dbOf(double amp) => amp <= 0 ? -999.0 : 20 * math.log(amp) / math.ln10;

double aliased(double freq, int outRate) {
  var f = freq % outRate;
  if (f > outRate / 2) f = outRate - f;
  return f;
}

void main(List<String> args) {
  var zc = 32;
  for (final a in args) {
    if (a.startsWith('--zc=')) zc = int.parse(a.substring(5));
  }
  const rates = [16000, 24000, 44100, 48000];
  for (final inRate in rates) {
    for (final outRate in rates) {
      if (inRate == outRate) continue;
      final minNyq = math.min(inRate, outRate) / 2;
      // Passband ripple.
      var rippleDb = 0.0;
      for (final frac in [0.1, 0.25, 0.5, 0.75, 0.9]) {
        final f = frac * minNyq;
        final out = resampleFloat32WindowedSinc(
            sine(inRate, f, inRate), inRate, outRate,
            zeroCrossingsPerSide: zc);
        final trim = (out.length * 0.1).floor();
        final amp = ampAt(out, outRate, f, trim);
        final d = dbOf(amp).abs();
        if (d > rippleDb) rippleDb = d;
      }
      // Stopband / images.
      double? worstStopDb;
      if (outRate < inRate) {
        // Downsampling: input tones above output Nyquist must alias
        // to <-50 dB at their folded frequency.
        for (final mult in [1.125, 1.5, 2.0, 3.0]) {
          final f = mult * outRate / 2;
          if (f >= inRate / 2) continue;
          final out = resampleFloat32WindowedSinc(
              sine(inRate, f, inRate), inRate, outRate,
              zeroCrossingsPerSide: zc);
          final trim2 = (out.length * 0.1).floor();
          final amp = ampAt(out, outRate, aliased(f, outRate), trim2);
          final d = dbOf(amp);
          if (worstStopDb == null || d > worstStopDb) worstStopDb = d;
        }
      } else {
        // Upsampling: input tone at f0 must not produce images at
        // k*inRate +/- f0. Images above output Nyquist fold back to
        // fold(k*inRate +/- f0) and ARE observable there, so fold
        // every candidate into [0, outRate/2] and measure all of
        // them (deduplicated, excluding the fundamental itself).
        for (final baseFreq in [440.0, 3000.0]) {
          final out = resampleFloat32WindowedSinc(
              sine(inRate, baseFreq, inRate), inRate, outRate,
              zeroCrossingsPerSide: zc);
          final trim2 = (out.length * 0.1).floor();
          final measured = <double>{};
          for (var k = 1; k <= 3; k++) {
            for (final imgRaw in [
              k * inRate - baseFreq,
              k * inRate + baseFreq,
            ]) {
              final folded = aliased(imgRaw, outRate);
              if (folded <= 0 || (folded - baseFreq).abs() < 1.0) continue;
              if (!measured.add(folded)) continue;
              final amp = ampAt(out, outRate, folded, trim2);
              final d = dbOf(amp);
              if (worstStopDb == null || d > worstStopDb) worstStopDb = d;
            }
          }
        }
      }

      // THD+N at 440 Hz: residual after fundamental projection.
      final out440 = resampleFloat32WindowedSinc(
          sine(inRate, 440, inRate), inRate, outRate,
          zeroCrossingsPerSide: zc);
      final trim = (out440.length * 0.1).floor();
      var a = 0.0, b = 0.0;
      for (var i = trim; i < out440.length - trim; i++) {
        final w = 2 * math.pi * 440 * i / outRate;
        a += out440[i] * math.cos(w);
        b += out440[i] * math.sin(w);
      }
      final nSeg = out440.length - 2 * trim;
      // THD+N projection==least-squares only for integer cycles.
      final cycles = 440 * nSeg / outRate;
      if ((cycles - cycles.round()).abs() > 1e-9) {
        throw StateError(
            'THD fixture must span integer 440Hz cycles, got $cycles');
      }
      a *= 2 / nSeg;
      b *= 2 / nSeg;
      var residSq = 0.0;
      var fundSq = 0.0;
      for (var i = trim; i < out440.length - trim; i++) {
        final w = 2 * math.pi * 440 * i / outRate;
        final fit = a * math.cos(w) + b * math.sin(w);
        final r = out440[i] - fit;
        residSq += r * r;
        fundSq += fit * fit;
      }
      final thdnDb = 10 * math.log(residSq / fundSq) / math.ln10;

      // Boundary error vs ideal sine at 440 Hz.
      var boundaryErr = 0.0;
      for (var i = 0; i < out440.length; i++) {
        if (i < 200 || i >= out440.length - 200) {
          final ideal = math.sin(2 * math.pi * 440 * i / outRate);
          final e = (out440[i] - ideal).abs();
          if (e > boundaryErr) boundaryErr = e;
        }
      }

      // Impulse delay.
      final impulse = Float32List(inRate ~/ 10);
      impulse[inRate ~/ 20] = 1.0;
      final impOut = resampleFloat32WindowedSinc(impulse, inRate, outRate,
          zeroCrossingsPerSide: zc);
      var peakIdx = 0;
      for (var i = 1; i < impOut.length; i++) {
        if (impOut[i].abs() > impOut[peakIdx].abs()) peakIdx = i;
      }
      final expectedPeak = (inRate ~/ 20) * outRate / inRate;

      print(jsonEncode({
        'inRate': inRate,
        'outRate': outRate,
        'zc': zc,
        'passbandRippleDb': rippleDb,
        'worstStopDb': worstStopDb,
        'thdnDb440': thdnDb,
        'boundaryMaxErr440': boundaryErr,
        'impulsePeakErrSamples': peakIdx - expectedPeak,
        'countOk':
            out440.length == resampledSampleCount(inRate, inRate, outRate),
      }));
    }
  }
}
