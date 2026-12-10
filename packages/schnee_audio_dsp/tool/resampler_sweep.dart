/// Frequency-response sweep for the Pure Dart windowed-sinc resampler.
///
/// Usage: `dart run tool/resampler_sweep.dart`
///
/// Prints one JSON object per (ratio, frequency) measurement:
/// input sine amplitude 1.0 at the given frequency, output amplitude
/// measured at the aliased frequency in the output rate (Goertzel
/// over the interior, excluding kernel edge regions). Host JIT
/// measurements only — device performance is NOT_RUN (see
/// docs/validation/poc-acceptance-criteria.md).
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

double amplitudeAt(Float32List x, int rate, double freq, int from, int to) {
  final end = math.min(to, x.length);
  var re = 0.0;
  var im = 0.0;
  for (var i = from; i < end; i++) {
    final w = 2 * math.pi * freq * i / rate;
    re += x[i] * math.cos(w);
    im -= x[i] * math.sin(w);
  }
  return 2 * math.sqrt(re * re + im * im) / (end - from);
}

double aliasedFreq(double freq, int inRate, int outRate) {
  // Fold freq into [0, outRate/2] by sampling-theory aliasing.
  var f = freq % outRate;
  if (f > outRate / 2) f = outRate - f;
  return f;
}

void main(List<String> args) {
  var zeroCrossings = 32;
  for (final a in args) {
    if (a.startsWith('--zc=')) {
      zeroCrossings = int.parse(a.substring(5));
    }
  }
  const ratios = [
    (48000, 16000),
    (48000, 44100),
    (44100, 48000),
    (16000, 48000),
  ];
  const freqs = [
    100.0,
    440.0,
    1000.0,
    3000.0,
    6000.0,
    7000.0,
    7500.0,
    9000.0,
    12000.0,
    19000.0
  ];
  for (final (inRate, outRate) in ratios) {
    for (final freq in freqs) {
      if (freq >= inRate / 2) continue;
      final n = inRate ~/ 2; // 0.5 s
      final input = Float32List.fromList([
        for (var i = 0; i < n; i++) math.sin(2 * math.pi * freq * i / inRate),
      ]);
      final out = resampleFloat32WindowedSinc(input, inRate, outRate,
          zeroCrossingsPerSide: zeroCrossings);
      final aliasF = aliasedFreq(freq, inRate, outRate);
      final edge = (out.length * 0.1).floor();
      final amp = amplitudeAt(out, outRate, aliasF, edge, out.length - edge);
      print(jsonEncode({
        'inRate': inRate,
        'outRate': outRate,
        'freq': freq,
        'aliasFreq': aliasF,
        'amp': amp,
        'ampDb': amp <= 0 ? -999.0 : 20 * math.log(amp) / math.ln10,
        'zeroCrossings': zeroCrossings,
        'outCount': out.length,
        'expectedCount': resampledSampleCount(n, inRate, outRate),
      }));
    }
  }
}
