/// Shared TitaNet frontend approximation for the isolated PoCs.
/// (See bin/titanet_poc.dart header for the parity caveats.)
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

/// NeMo-style frontend approximation: log-mel (our LogMelConfig),
/// per-feature standardization over time, zero-pad frame count to a
/// multiple of 16. (Exact NeMo preprocessor parity is NOT claimed;
/// both speakers go through the identical frontend here.)
({Float32List mel, int frames}) frontend(Float32List samples16k) {
  final frames = computeLogMelSpectrogram(
      samples16k, const LogMelConfig(sampleRate: 16000));
  final t = frames.length;
  final bins = frames.first.length;
  final mean = Float64List(bins);
  for (final f in frames) {
    for (var j = 0; j < bins; j++) {
      mean[j] += f[j];
    }
  }
  for (var j = 0; j < bins; j++) {
    mean[j] /= t;
  }
  final std = Float64List(bins);
  for (final f in frames) {
    for (var j = 0; j < bins; j++) {
      final d = f[j] - mean[j];
      std[j] += d * d;
    }
  }
  for (var j = 0; j < bins; j++) {
    std[j] = math.sqrt(std[j] / t);
    if (std[j] == 0) std[j] = 1;
  }
  final paddedT = ((t + 15) ~/ 16) * 16;
  final mel = Float32List(bins * paddedT);
  for (var i = 0; i < t; i++) {
    for (var j = 0; j < bins; j++) {
      mel[j * paddedT + i] = (frames[i][j] - mean[j]) / std[j];
    }
  }
  return (mel: mel, frames: t);
}

/// L2-normalizes [v] (returns it unchanged when the norm is zero).
List<double> l2Norm(List<double> v) {
  var n = 0.0;
  for (final x in v) {
    n += x * x;
  }
  n = math.sqrt(n);
  return n == 0 ? v : [for (final x in v) x / n];
}
