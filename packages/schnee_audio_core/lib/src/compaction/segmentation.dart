/// Uniform sub-segmentation of speech runs (pipeline Section 3).
///
/// Splits each merged speech run into fixed windows advanced by a
/// hop, for downstream embedding extraction. This is the self-made
/// segmentation stage used instead of a learned segmentation model
/// (docs/investigation/speaker-embedding-2026-12-10.md Section 3):
/// speaker changes inside a window and overlapping speech inside a
/// window cannot be separated by this stage, which is a documented
/// limitation measured as miss/confusion downstream.
///
/// Rules:
/// - Runs are union-merged first (overlapping inputs collapse).
/// - A run no longer than [windowSamples] stays a single segment.
/// - Otherwise windows start at the run start and advance by
///   [hopSamples]; a final tail shorter than half the window is
///   absorbed into the previous segment instead of emitting a tiny
///   segment (short segments have unreliable embeddings).
/// - Output ranges are half-open `[start, end)` in source samples,
///   sorted and non-overlapping except for intentional hop overlap.
library;

/// Splits [runs] (any order/overlap) into uniform windows.
List<({int start, int end})> segmentRuns(
  List<({int start, int end})> runs, {
  required int windowSamples,
  required int hopSamples,
}) {
  if (windowSamples <= 0) {
    throw ArgumentError.value(
        windowSamples, 'windowSamples', 'must be positive');
  }
  if (hopSamples <= 0 || hopSamples > windowSamples) {
    throw ArgumentError.value(
        hopSamples, 'hopSamples', 'must be in (0, windowSamples]');
  }
  for (final r in runs) {
    if (r.start < 0 || r.end < r.start) {
      throw ArgumentError('invalid run (${r.start}, ${r.end}): '
          'require 0 <= start <= end');
    }
  }
  if (runs.isEmpty) return const [];

  final sorted = [...runs]..sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      return byStart != 0 ? byStart : a.end.compareTo(b.end);
    });
  // Union-merge.
  final merged = <({int start, int end})>[];
  var curStart = sorted.first.start;
  var curEnd = sorted.first.end;
  for (var i = 1; i < sorted.length; i++) {
    final r = sorted[i];
    if (r.start <= curEnd) {
      if (r.end > curEnd) curEnd = r.end;
    } else {
      merged.add((start: curStart, end: curEnd));
      curStart = r.start;
      curEnd = r.end;
    }
  }
  merged.add((start: curStart, end: curEnd));

  // Zero-length runs produce no segments (documented contract).
  final nonempty = [
    for (final r in merged)
      if (r.end > r.start) r,
  ];
  final segments = <({int start, int end})>[];
  for (final run in nonempty) {
    final len = run.end - run.start;
    if (len <= windowSamples) {
      segments.add(run);
      continue;
    }
    var start = run.start;
    while (true) {
      final end =
          start + windowSamples > run.end ? run.end : start + windowSamples;
      final tailRemaining = run.end - end;
      if (tailRemaining > 0 && tailRemaining * 2 < windowSamples) {
        // Absorb the tiny tail into this segment.
        segments.add((start: start, end: run.end));
        break;
      }
      segments.add((start: start, end: end));
      if (end >= run.end) break;
      start += hopSamples;
      if (start >= run.end) break;
    }
  }
  return List<({int start, int end})>.unmodifiable(segments);
}

/// Two-threshold (hysteresis) speech-run extraction from per-step VAD
/// probabilities (e.g. Silero-style frame probabilities).
///
/// State machine: a run starts at the first step whose probability
/// reaches [onsetThreshold] and ends at the first later step below
/// [offsetThreshold]; probabilities between the thresholds keep the
/// current state (prevents chattering around a single threshold).
/// Runs closer than [minSilenceSamples] are then merged, and runs
/// shorter than [minSpeechSamples] are dropped. All durations are in
/// source samples (step index x [samplesPerStep]); callers convert
/// from milliseconds at their own sample rate (Silero's published
/// defaults at 16 kHz are onset 0.5 / offset 0.35 / min_speech 250 ms
/// / min_silence 100 ms -- see
/// docs/investigation/diarization-algorithms-2026-12-10.md).
///
/// NOTE: threshold/duration *values* follow Silero's defaults,
/// but this state machine is SchneeAudio's own (merge when gap <
/// minSilenceSamples, keep when length >= minSpeechSamples); it is
/// not a bit-exact port of Silero's iterator.
///
/// Probabilities must be finite and within [0, 1]; anything else is
/// rejected with [ArgumentError] rather than silently clamped.
List<({int start, int end})> hysteresisSpeechRuns(
  List<double> probs, {
  required int samplesPerStep,
  double onsetThreshold = 0.5,
  double offsetThreshold = 0.35,
  int minSpeechSamples = 0,
  int minSilenceSamples = 0,
}) {
  if (samplesPerStep <= 0) {
    throw ArgumentError.value(
        samplesPerStep, 'samplesPerStep', 'must be positive');
  }
  if (onsetThreshold.isNaN ||
      offsetThreshold.isNaN ||
      offsetThreshold < 0 ||
      onsetThreshold > 1 ||
      offsetThreshold > onsetThreshold) {
    throw ArgumentError('require 0 <= offsetThreshold <= onsetThreshold '
        '<= 1, got onset=$onsetThreshold offset=$offsetThreshold');
  }
  if (minSpeechSamples < 0 || minSilenceSamples < 0) {
    throw ArgumentError('min durations must be non-negative');
  }
  for (final v in probs) {
    if (v.isNaN || v.isInfinite || v < 0 || v > 1) {
      throw ArgumentError.value(
          v, 'probs', 'must be finite probabilities in [0, 1]');
    }
  }
  if (probs.isEmpty) return const [];

  final raw = <({int start, int end})>[];
  var inRun = false;
  var startStep = 0;
  for (var i = 0; i < probs.length; i++) {
    final v = probs[i];
    if (!inRun && v >= onsetThreshold) {
      inRun = true;
      startStep = i;
    } else if (inRun && v < offsetThreshold) {
      raw.add((start: startStep * samplesPerStep, end: i * samplesPerStep));
      inRun = false;
    }
  }
  if (inRun) {
    raw.add((
      start: startStep * samplesPerStep,
      end: probs.length * samplesPerStep
    ));
  }

  // Merge runs separated by less than minSilenceSamples.
  final merged = <({int start, int end})>[];
  for (final r in raw) {
    if (merged.isNotEmpty && r.start - merged.last.end < minSilenceSamples) {
      merged[merged.length - 1] = (start: merged.last.start, end: r.end);
    } else {
      merged.add(r);
    }
  }
  // Drop runs shorter than minSpeechSamples.
  final out = [
    for (final r in merged)
      if (r.end - r.start >= minSpeechSamples) r,
  ];
  return List<({int start, int end})>.unmodifiable(out);
}

/// Expands each run by [padSamples] on both sides (boundary
/// correction for VAD edge misses), clips to `[0, totalSamples]`
/// when given, and union-merges overlaps. Runs extending beyond
/// [totalSamples] are clipped, not rejected (callers own clock
/// sanity of inputs); without [totalSamples] expansion saturates
/// at 2^62 instead of overflowing. Input runs may be in any
/// order. This only widens candidate speech intervals; it does not
/// assert the padded regions are speech (downstream VAD confidence
/// / segmentation decides), which is why callers measure DER
/// before/after on their own fixtures.
List<({int start, int end})> expandSpeechRuns(
  List<({int start, int end})> runs, {
  required int padSamples,
  int? totalSamples,
}) {
  if (padSamples < 0) {
    throw ArgumentError.value(padSamples, 'padSamples', 'must be >= 0');
  }
  if (totalSamples != null && totalSamples < 0) {
    throw ArgumentError.value(totalSamples, 'totalSamples', 'must be >= 0');
  }
  for (final r in runs) {
    if (r.start < 0 || r.end < r.start) {
      throw ArgumentError(
          'invalid run (${r.start}, ${r.end}): require 0 <= start <= end');
    }
  }
  // Zero-length runs produce nothing (same contract as segmentRuns):
  // padding must not invent phantom intervals from empty runs.
  final nonempty = [
    for (final r in runs)
      if (r.end > r.start) r
  ];
  if (nonempty.isEmpty) return const [];

  final cap = totalSamples ?? (1 << 62);
  final expanded = <({int start, int end})>[];
  for (final r in nonempty) {
    // Saturating, comparison-first padding/clipping (no overflow).
    final start = padSamples >= r.start ? 0 : r.start - padSamples;
    final room = cap - r.end;
    final end = (room < 0 || padSamples >= room) ? cap : r.end + padSamples;
    if (end > start) expanded.add((start: start, end: end));
  }
  if (expanded.isEmpty) return const [];
  expanded.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.end.compareTo(b.end);
  });
  final merged = <({int start, int end})>[];
  var curStart = expanded.first.start;
  var curEnd = expanded.first.end;
  for (var i = 1; i < expanded.length; i++) {
    final r = expanded[i];
    if (r.start <= curEnd) {
      if (r.end > curEnd) curEnd = r.end;
    } else {
      merged.add((start: curStart, end: curEnd));
      curStart = r.start;
      curEnd = r.end;
    }
  }
  merged.add((start: curStart, end: curEnd));
  return List<({int start, int end})>.unmodifiable([
    for (final r in merged)
      if (r.end > r.start) r,
  ]);
}
