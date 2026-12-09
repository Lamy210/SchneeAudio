/// Experimental offline windowed-sinc resampler (PoC candidate).
///
/// Despite the filter family name, the implementation is a direct
/// convolution (no polyphase decomposition / phase caching); the
/// public function name is kept short. Complexity is
/// O(outputSamples * tapsPerOutput) with a bounded kernel (see the
/// zero-crossings cap below).
///
/// Status: **PoC prototype, not the adopted P0 resampler.** The adopted
/// design target is SpeexDSP via FFI (dsp-pipeline.md Section 1), gated
/// on OSS primary evidence and an ARM64 build proof. This pure-Dart
/// implementation exists so the Pure Dart option can be measured
/// against the same reference tests (alias suppression, sine
/// preservation, impulse delay, sample counts) before any decision.
///
/// Properties (whole-buffer, offline, zero-phase):
/// - Windowed sinc kernel, Blackman window, anti-alias cutoff scaled
///   by min(1, outRate/inRate). DC gain is normalized per output
///   sample (including edges), so constant signals are exact.
/// - Output count follows the fixed floor rule
///   [resampledSampleCount]; output sample n is centered on input
///   position n * inRate/outRate. In the interior (at least the
///   kernel half-width away from the edges) the kernel is symmetric,
///   i.e. zero-phase. At the edges the kernel is truncated to the
///   available samples and renormalized, which breaks symmetry:
///   zero-phase and flat response hold only in the interior, and
///   edge samples have larger error (measured in tests).
/// - This is NOT a streaming resampler: it has no carry-over state and
///   must not be used where SpeexDSP-style streaming delay semantics
///   are expected. TimeMap integration would need a streaming design
///   with an explicit measured delay.
///
/// Rates are restricted to the P0 set (16k/24k/48k) like the rest of
/// the package. Non-finite input samples are rejected.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'resampler_math.dart';

double _sinc(double x) {
  if (x == 0.0) return 1.0;
  final px = math.pi * x;
  return math.sin(px) / px;
}

double _blackman(double x) {
  // Blackman window on [-1, 1]: 0.42 + 0.5cos(pi x) + 0.08cos(2pi x).
  return 0.42 + 0.5 * math.cos(math.pi * x) + 0.08 * math.cos(2 * math.pi * x);
}

/// Resamples mono [input] from [inRate] to [outRate] (offline).
///
/// [zeroCrossingsPerSide] is the sinc kernel half-width in scaled
/// (cutoff-relative) zero crossings; larger values narrow the
/// transition band at linear cost in time. Default 16.
Float32List resampleFloat32WindowedSinc(
  Float32List input,
  int inRate,
  int outRate, {
  int zeroCrossingsPerSide = 16,
}) {
  if (!isSupportedSampleRate(inRate) || !isSupportedSampleRate(outRate)) {
    throw FormatMismatchError(
        message: 'unsupported sample-rate conversion $inRate -> $outRate');
  }
  if (zeroCrossingsPerSide <= 0 || zeroCrossingsPerSide > 1024) {
    throw ArgumentError.value(zeroCrossingsPerSide, 'zeroCrossingsPerSide',
        'must be in [1, 1024] (cost grows linearly with kernel width)');
  }
  for (final v in input) {
    if (v.isNaN || v.isInfinite) {
      throw FormatMismatchError(
          message: 'non-finite input sample cannot be resampled');
    }
  }
  if (input.isEmpty) {
    return Float32List(0);
  }
  if (inRate == outRate) {
    return Float32List.fromList(input);
  }
  final outCount = resampledSampleCount(input.length, inRate, outRate);
  final out = Float32List(outCount);
  final scale = math.min(1.0, outRate / inRate);
  final halfWidth = zeroCrossingsPerSide / scale;
  final ratio = inRate / outRate;
  for (var n = 0; n < outCount; n++) {
    final t = n * ratio;
    final lo = math.max(0, (t - halfWidth).ceil());
    final hi = math.min(input.length - 1, (t + halfWidth).floor());
    var acc = 0.0;
    var wsum = 0.0;
    for (var i = lo; i <= hi; i++) {
      final dx = i - t;
      final w = _sinc(scale * dx) * _blackman(dx / halfWidth);
      acc += input[i] * w;
      wsum += w;
    }
    out[n] = wsum == 0.0 ? 0.0 : acc / wsum;
  }
  return out;
}
