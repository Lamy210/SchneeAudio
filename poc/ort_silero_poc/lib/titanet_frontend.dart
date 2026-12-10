/// TitaNet frontend compatible with the NeMo preprocessor for the
/// isolated PoCs. (See docs/investigation/titanet-frontend-parity-
/// 2026-12-10.md for the measured parity and its limits.)
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

/// NeMo-preprocessor-compatible frontend for TitaNet-Small:
/// log-mel via [LogMelConfig.nemoTitaNet] (Slaney mel + area norm,
/// pre-emphasis 0.97, torch.stft-style centering pad 256 with window
/// offset 56, ln(power + 2^-24)), truncated to NeMo's valid frame
/// count floor(N / 160), then per-feature standardization with the
/// unbiased std (/(T-1)) + 1e-5 epsilon exactly as NeMo computes it.
///
/// The returned mel is EXACT-length (no pad-to-16): the exported
/// ONNX has masked convolutions disabled, so zero-padded tail
/// frames leak into the embedding; feeding T == length matches the
/// NeMo mask-ON reference (measured parity in
/// docs/investigation/titanet-frontend-parity-2026-12-10.md).
/// Contract: input must contain at least 2 hops (320 samples at
/// 16 kHz) so at least 2 valid frames exist for the unbiased std.
/// Shorter inputs are rejected instead of silently producing a
/// degenerate (content-independent) embedding.
({Float32List mel, int frames}) frontend(Float32List samples16k) {
  const hop = 160;
  if (samples16k.length < 2 * hop) {
    throw ArgumentError.value(samples16k.length, 'samples16k',
        'frontend requires at least ${2 * hop} samples (2 frames)');
  }
  final allFrames =
      computeLogMelSpectrogram(samples16k, LogMelConfig.nemoTitaNet());
  // NeMo masks centered framing to floor(N / hop) valid frames.
  final validT = samples16k.length ~/ hop;
  final t = validT < allFrames.length ? validT : allFrames.length;
  final frames = allFrames.sublist(0, t);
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
    // NeMo per-feature norm: sqrt(sum / (T-1)) + 1e-5 (CONSTANT).
    std[j] = t > 1 ? math.sqrt(std[j] / (t - 1)) + 1e-5 : 1.0;
  }
  final mel = Float32List(bins * t);
  for (var i = 0; i < t; i++) {
    for (var j = 0; j < bins; j++) {
      mel[j * t + i] = (frames[i][j] - mean[j]) / std[j];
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
