/// Downstream quality harness (host): resampling impact on log-mel
/// features, as a proxy for VAD/embedding frontend sensitivity.
///
/// Generates a deterministic synthetic "speech-like" signal (harmonic
/// bursts with gaps) sampled natively at 16 kHz and at 48 kHz,
/// resamples 48k -> 16k with each quality profile, computes log-mel
/// frames for both, and reports per-frame cosine similarity stats.
///
/// Usage: `dart run tool/downstream_harness.dart`
/// ASR/embedding end-to-end quality remains NOT_RUN (no approved
/// models); this harness measures frontend-feature agreement only.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

/// Continuous synthetic signal: harmonic bursts separated by silence.
double signalAt(double t) {
  final burst = t % 1.0;
  if (burst > 0.6) return 0.0;
  final env = math.sin(math.pi * burst / 0.6);
  var v = 0.0;
  for (var h = 1; h <= 8; h++) {
    v += (1.0 / h) * math.sin(2 * math.pi * 120 * h * t);
  }
  return 0.4 * env * v;
}

Float32List generate(int rate) => Float32List.fromList([
      for (var i = 0; i < rate * 3; i++) signalAt(i / rate),
    ]);

double medianCosine(List<Float32List> a, List<Float32List> b) {
  final cosines = <double>[];
  final n = math.min(a.length, b.length);
  for (var i = 0; i < n; i++) {
    var dot = 0.0, na = 0.0, nb = 0.0;
    for (var j = 0; j < a[i].length; j++) {
      dot += a[i][j] * b[i][j];
      na += a[i][j] * a[i][j];
      nb += b[i][j] * b[i][j];
    }
    if (na > 0 && nb > 0) cosines.add(dot / (math.sqrt(na) * math.sqrt(nb)));
  }
  cosines.sort();
  return cosines.isEmpty ? 0.0 : cosines[cosines.length ~/ 2];
}

/// Centered cosine (per-frame mean removed) — sensitive to shape,
/// not dominated by the common dB offset of log-mel vectors.
double medianCenteredCosine(List<Float32List> a, List<Float32List> b) {
  final cosines = <double>[];
  final n = math.min(a.length, b.length);
  for (var i = 0; i < n; i++) {
    double meanOf(List<double> v) => v.reduce((x, y) => x + y) / v.length;
    final ma = meanOf(a[i]);
    final mb = meanOf(b[i]);
    var dot = 0.0, na = 0.0, nb = 0.0;
    for (var j = 0; j < a[i].length; j++) {
      final da = a[i][j] - ma;
      final db = b[i][j] - mb;
      dot += da * db;
      na += da * da;
      nb += db * db;
    }
    if (na > 0 && nb > 0) cosines.add(dot / (math.sqrt(na) * math.sqrt(nb)));
  }
  cosines.sort();
  return cosines.isEmpty ? 0.0 : cosines[cosines.length ~/ 2];
}

/// Median per-bin absolute difference in dB.
double medianBinMaeDb(List<Float32List> a, List<Float32List> b) {
  final maes = <double>[];
  final n = math.min(a.length, b.length);
  for (var i = 0; i < n; i++) {
    var sum = 0.0;
    for (var j = 0; j < a[i].length; j++) {
      sum += (a[i][j] - b[i][j]).abs();
    }
    maes.add(sum / a[i].length);
  }
  maes.sort();
  return maes.isEmpty ? 0.0 : maes[maes.length ~/ 2];
}

void main() {
  final native16 = generate(16000);
  final source48 = generate(48000);
  final config = const LogMelConfig(sampleRate: 16000);
  final refMel = computeLogMelSpectrogram(native16, config);

  for (final profile in ResamplerQualityProfile.values) {
    final resampled =
        resampleFloat32WindowedSinc(source48, 48000, 16000, profile: profile);
    final mel = computeLogMelSpectrogram(resampled, config);
    print(jsonEncode({
      'profile': profile.name,
      'zc': profile.zeroCrossingsPerSide,
      'medianMelCosineVsNative16k': medianCosine(refMel, mel),
      'medianCenteredCosine': medianCenteredCosine(refMel, mel),
      'medianBinMaeDb': medianBinMaeDb(refMel, mel),
      'frames': mel.length,
      'refFrames': refMel.length,
    }));
  }
}
