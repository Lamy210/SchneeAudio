/// Adaptive chunk planning over a source span (OPT-02 chunking).
///
/// Rules (docs/design/pipeline-and-timemap.md Section 1.3):
/// - Each chunk is at most `maxChunkSamples` source samples (except
///   that an overlap rewind can make the *effective* next start
///   smaller; spans themselves never exceed the maximum).
/// - Split points are chosen near the target length: among silence-gap
///   midpoints in the latter half of the window, the longest gap wins
///   (ties go to the latest midpoint, closest to the target). This
///   prevents pathological tiny chunks when speech is dense. Failing
///   that, the last speech-run end in the latter half; failing that
///   (one long speech run), a hard split at `current + maxChunkSamples`.
/// - `overlapSamples` rewinds the next chunk start into the previous
///   chunk (progress is enforced: a split must advance the cursor).
///   Each plan records its ACTUAL overlap with the previous chunk
///   (0 for the first plan).
/// - `paddingSamples` is recorded on the plan only; the SDK does not
///   extend spans implicitly. The caller decides padding semantics
///   (ChunkPlan contract, core-contracts.md Section 8.2).
/// - P0 supports only `encodedFormat == 'pcm16'` (or null); anything
///   else is rejected with FormatMismatchError (pipeline Section 6.1).
library;

import '../contracts.dart';
import '../pipeline_types.dart';
import 'compaction.dart';

/// Builds [ChunkPlan]s covering `[sourceSpanStart, sourceSpanEnd)`.
List<ChunkPlan> buildChunkPlans({
  required int sourceSpanStart,
  required int sourceSpanEnd,
  required int maxChunkSamples,
  required List<VadSegment> speechSegments,
  int paddingSamples = 0,
  int overlapSamples = 0,
  String? encodedFormat = 'pcm16',
  String? inputDigest,
  String? processingProfile,
}) {
  if (sourceSpanStart < 0 || sourceSpanStart >= sourceSpanEnd) {
    throw ArgumentError('invalid source span '
        '[$sourceSpanStart, $sourceSpanEnd)');
  }
  if (maxChunkSamples <= 0) {
    throw ArgumentError.value(
        maxChunkSamples, 'maxChunkSamples', 'must be positive');
  }
  if (paddingSamples < 0) {
    throw ArgumentError.value(
        paddingSamples, 'paddingSamples', 'must be non-negative');
  }
  if (overlapSamples < 0 || overlapSamples >= maxChunkSamples) {
    throw ArgumentError.value(
        overlapSamples, 'overlapSamples', 'must be in [0, maxChunkSamples)');
  }
  if (encodedFormat != null && encodedFormat != 'pcm16') {
    throw FormatMismatchError(
        message: 'unsupported encodedFormat "$encodedFormat" '
            '(P0 supports only "pcm16" or null)');
  }

  final runs = mergeVadRuns(speechSegments);
  final plans = <ChunkPlan>[];
  var current = sourceSpanStart;
  var runCursor = 0;
  int? previousEnd;

  void addPlan(int start, int end) {
    final actualOverlap = previousEnd == null
        ? 0
        : (previousEnd! - start).clamp(0, overlapSamples);
    plans.add(ChunkPlan(
      sourceSpanStart: start,
      sourceSpanEnd: end,
      paddingSamples: paddingSamples,
      overlapSamples: actualOverlap,
      encodedFormat: encodedFormat,
      inputDigest: inputDigest,
      processingProfile: processingProfile,
    ));
    previousEnd = end;
  }

  while (true) {
    final remaining = sourceSpanEnd - current;
    if (remaining <= maxChunkSamples) {
      addPlan(current, sourceSpanEnd);
      break;
    }
    final windowEnd = current + maxChunkSamples;
    while (runCursor < runs.length && runs[runCursor].end < current) {
      runCursor++;
    }
    final split = _chooseSplit(current, windowEnd, runs, runCursor) ??
        windowEnd; // hard split fallback
    if (split <= current) {
      throw StateError('internal: non-advancing split at $split');
    }
    addPlan(current, split);
    final next = split - overlapSamples;
    current = next > current ? next : split;
  }
  return List<ChunkPlan>.unmodifiable(plans);
}

/// Chooses a split point near the target: midpoint of the longest
/// silence gap in the latter half of `(start, windowEnd]`
/// (ties: latest midpoint), else the last speech-run end in the
/// latter half, else null (caller hard-splits at windowEnd).
int? _chooseSplit(int start, int windowEnd, List<({int start, int end})> runs,
    int fromIndex) {
  final halfStart = start + (windowEnd - start) ~/ 2;
  int? bestGapMid;
  var bestGapLen = -1;
  int? lastSpeechEnd;

  for (var i = fromIndex; i < runs.length; i++) {
    final run = runs[i];
    if (run.start > windowEnd) {
      break;
    }
    // Note: a run ending exactly at [start] still defines the gap that
    // follows it; its midpoint may lie inside the window.
    if (run.end <= windowEnd && run.end >= halfStart && run.end > start) {
      lastSpeechEnd = run.end;
    }
    if (i + 1 < runs.length) {
      final gapStart = run.end;
      final gapEnd = runs[i + 1].start;
      // Overflow-safe midpoint.
      final mid = gapStart + (gapEnd - gapStart) ~/ 2;
      final gapLen = gapEnd - gapStart;
      if (mid >= halfStart &&
          mid <= windowEnd &&
          mid > start &&
          (gapLen > bestGapLen ||
              (gapLen == bestGapLen &&
                  (bestGapMid == null || mid > bestGapMid)))) {
        bestGapLen = gapLen;
        bestGapMid = mid;
      }
    }
  }
  return bestGapMid ?? lastSpeechEnd;
}
