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
