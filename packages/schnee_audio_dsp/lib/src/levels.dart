/// Gain application and level measurement (peak / RMS / dBFS).
///
/// Rules (docs/design/dsp-pipeline.md Section 4):
/// - All math happens in Float32 normalized space [-1.0, 1.0]; integer
///   inputs are decoded first. No window function in P0 (rectangular).
/// - Gain output saturates to [-1.0, 1.0] pre-encode; every clipped
///   sample is counted in [ClippingInfo] (never silently dropped).
/// - dBFS uses a -200.0 floor instead of -infinity for silence.
/// - NaN/Inf samples in Float32 input are rejected with
///   [FormatMismatchError] (via decodeToFloat32).
library;

import 'dart:math' as math;

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'pcm_conversion.dart';

/// Diagnostics for samples clipped during gain/PCM conversion.
///
/// This is a DSP-owned diagnostic type (core-contracts.md Section 10:
/// not part of the Core contract). It is returned from [applyGain].
class ClippingInfo {
  /// Number of individual channel samples whose pre-saturation value
  /// was outside [-1.0, 1.0].
  final int clippedSampleCount;

  /// Largest amount by which a sample exceeded the [-1.0, 1.0] range
  /// (0.0 when nothing clipped).
  final double maxExcess;

  /// Sample-frame index (within the frame) of the first clipped sample,
  /// or null when nothing clipped.
  final int? firstClippingPosition;

  const ClippingInfo({
    required this.clippedSampleCount,
    required this.maxExcess,
    this.firstClippingPosition,
  });

  /// Shared immutable instance for "nothing clipped".
  static const ClippingInfo none = ClippingInfo(
    clippedSampleCount: 0,
    maxExcess: 0.0,
  );

  bool get hasClipping => clippedSampleCount > 0;

  @override
  String toString() => 'ClippingInfo(clipped=$clippedSampleCount, '
      'maxExcess=$maxExcess, first=$firstClippingPosition)';
}

/// Overall level measurement for one frame.
class LevelMeasurement {
  /// Maximum absolute sample value across all channels.
  final double peak;

  /// Root-mean-square over all samples (all channels interleaved).
  final double rms;

  /// 20*log10(peak), floored at -200.0.
  final double peakDbfs;

  /// 20*log10(rms), floored at -200.0.
  final double rmsDbfs;

  const LevelMeasurement({
    required this.peak,
    required this.rms,
    required this.peakDbfs,
    required this.rmsDbfs,
  });

  @override
  String toString() => 'LevelMeasurement(peak=$peak, rms=$rms, '
      'peakDbfs=$peakDbfs, rmsDbfs=$rmsDbfs)';
}

/// dBFS floor for digital silence (Section 4.1).
const double dbfsFloor = -200.0;

double _toDbfs(double linear) {
  if (linear <= 0.0) {
    return dbfsFloor;
  }
  return math.max(dbfsFloor, 20.0 * math.log(linear) / math.ln10);
}

/// Applies linear [gainLinear] to every sample of [frame], in float
/// space, saturating to [-1.0, 1.0] before encoding back to the frame's
/// own sample format. Returns the processed frame plus clipping info.
///
/// The format is unchanged, including formatRevision: gain is signal
/// processing, not a format change, so stream continuity is preserved
/// (format conversion/downmix do bump the revision). Negative gain is
/// allowed (phase inversion). [ClippingInfo.maxExcess] is clamped to
/// [double.maxFinite] when a huge gain overflows float64.
/// Throws [ArgumentError] for NaN/Inf gain and [FormatMismatchError]
/// for NaN/Inf float input samples.
({AudioFrame frame, ClippingInfo clipping}) applyGain(
    AudioFrame frame, double gainLinear) {
  if (gainLinear.isNaN || gainLinear.isInfinite) {
    throw ArgumentError.value(gainLinear, 'gainLinear', 'gain must be finite');
  }
  final floats = decodeToFloat32(frame);
  var clipped = 0;
  var maxExcess = 0.0;
  int? firstPosition;
  for (var i = 0; i < floats.length; i++) {
    final gained = floats[i] * gainLinear;
    if (gained > 1.0 || gained < -1.0) {
      clipped++;
      final excess = gained.abs() - 1.0;
      final clampedExcess = excess.isInfinite ? double.maxFinite : excess;
      if (clampedExcess > maxExcess) {
        maxExcess = clampedExcess;
      }
      firstPosition ??= i ~/ frame.format.channelCount;
      floats[i] = gained.clamp(-1.0, 1.0);
    } else {
      floats[i] = gained;
    }
  }
  final data = encodeFromFloat32(floats, frame.format.sampleFormat,
      formatContext: frame.format);
  final processed = AudioFrame(
    format: frame.format,
    startPosition: frame.startPosition,
    data: data,
    sampleCount: frame.sampleCount,
  );
  return (
    frame: processed,
    clipping: ClippingInfo(
      clippedSampleCount: clipped,
      maxExcess: maxExcess,
      firstClippingPosition: firstPosition,
    ),
  );
}

/// Overall peak/RMS/dBFS of [frame] across all channels.
///
/// Overall RMS definition (fixed here, clarifying dsp-pipeline.md
/// Section 4.1): sqrt(mean of squares over ALL channel samples), i.e.
/// the denominator is sampleCount * channelCount. Use
/// [measureChannelPeaks] for per-channel peaks.
/// An empty frame (sampleCount 0) measures as silence (0.0 / -200 dBFS).
LevelMeasurement measureLevels(AudioFrame frame) {
  final floats = decodeToFloat32(frame);
  if (floats.isEmpty) {
    return const LevelMeasurement(
        peak: 0.0, rms: 0.0, peakDbfs: dbfsFloor, rmsDbfs: dbfsFloor);
  }
  var peak = 0.0;
  var sumSq = 0.0;
  for (final v in floats) {
    final a = v.abs();
    if (a > peak) {
      peak = a;
    }
    sumSq += v * v;
  }
  final rms = math.sqrt(sumSq / floats.length);
  return LevelMeasurement(
    peak: peak,
    rms: rms,
    peakDbfs: _toDbfs(peak),
    rmsDbfs: _toDbfs(rms),
  );
}

/// Per-channel peak absolute values (index = channel).
/// An empty frame yields zeros for every channel.
List<double> measureChannelPeaks(AudioFrame frame) {
  final floats = decodeToFloat32(frame);
  final peaks = List<double>.filled(frame.format.channelCount, 0.0);
  final channels = frame.format.channelCount;
  for (var i = 0; i < floats.length; i++) {
    final ch = i % channels;
    final a = floats[i].abs();
    if (a > peaks[ch]) {
      peaks[ch] = a;
    }
  }
  return peaks;
}
