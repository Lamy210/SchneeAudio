/// Alignment of neutral external segments to the source clock
/// (ALIGN-01/02) and overlap difference notification.
///
/// Rules (docs/design/pipeline-and-timemap.md Section 3):
/// - `text` is preserved byte-for-byte; the SDK never normalizes,
///   filters, or spell-corrects external results.
/// - Overlaps are reported as structured [OverlapInfo] events; both
///   segments are always kept. The SDK never "resolves" an overlap.
/// - Segments outside the mapped derived range propagate
///   [FormatMismatchError] from the TimeMap restore step.
library;

import '../contracts.dart';
import '../pipeline_types.dart';
import '../timeline/time_map_restore.dart';

/// Detects overlaps between ADJACENT segment pairs in derived-start
/// order (docs/design/pipeline-and-timemap.md Section 3.3 step 2).
///
/// Only neighbouring pairs in sorted order are reported, so output size
/// is O(n) even for hierarchical ASR results (sentence + words), where
/// all-pairs enumeration would explode combinatorially. Types:
/// - `"full"`: identical derived ranges.
/// - `"nested"`: the later segment lies fully inside the earlier one.
/// - `"partial"`: ranges cross (neither contains the other in the
///   sorted sense above).
List<OverlapInfo> detectOverlaps(List<ExternalSegment> segments) {
  final sorted = [...segments]..sort((a, b) {
      final byStart = a.derivedStart.compareTo(b.derivedStart);
      if (byStart != 0) return byStart;
      return b.derivedEnd.compareTo(a.derivedEnd);
    });
  final result = <OverlapInfo>[];
  for (var i = 0; i + 1 < sorted.length; i++) {
    final earlier = sorted[i];
    final later = sorted[i + 1];
    if (later.derivedStart >= earlier.derivedEnd) {
      continue;
    }
    final overlapStart = later.derivedStart;
    final overlapEnd = earlier.derivedEnd < later.derivedEnd
        ? earlier.derivedEnd
        : later.derivedEnd;
    final String type;
    if (earlier.derivedStart == later.derivedStart &&
        earlier.derivedEnd == later.derivedEnd) {
      type = 'full';
    } else if (later.derivedEnd <= earlier.derivedEnd) {
      type = 'nested';
    } else {
      type = 'partial';
    }
    result.add(OverlapInfo(
      earlier: earlier,
      later: later,
      overlapStart: overlapStart,
      overlapEnd: overlapEnd,
      type: type,
    ));
  }
  return List<OverlapInfo>.unmodifiable(result);
}

/// Outcome of aligning a batch of external segments.
class AlignmentResult {
  /// Restored segments, in the same order as the input list.
  final List<AlignedSegment> aligned;

  /// Overlap difference notices for the input segments.
  final List<OverlapInfo> overlaps;

  AlignmentResult({
    required List<AlignedSegment> aligned,
    required List<OverlapInfo> overlaps,
  })  : aligned = List<AlignedSegment>.unmodifiable(aligned),
        overlaps = List<OverlapInfo>.unmodifiable(overlaps);
}

/// Like [alignSegments], but per-segment failures are collected instead
/// of aborting the batch: failed indices are reported with their error
/// and omitted from the aligned output (successful segments keep input
/// order and original text). Overlaps are computed over all inputs.
({AlignmentResult result, List<({int index, SchneeAudioError error})> failures})
    alignSegmentsLenient(TimeMap map, List<ExternalSegment> externals) {
  final aligned = <AlignedSegment>[];
  final failures = <({int index, SchneeAudioError error})>[];
  for (var i = 0; i < externals.length; i++) {
    final ext = externals[i];
    try {
      final restored =
          restoreDerivedRange(map, ext.derivedStart, ext.derivedEnd);
      aligned.add(AlignedSegment(
        text: ext.text,
        sourceStart: restored.sourceStart,
        sourceEnd: restored.sourceEnd,
        gapCrossed: restored.gapCrossed,
        isAmbiguous: restored.isAmbiguous,
        segmentId: ext.segmentId,
        metadata: ext.metadata,
      ));
    } on SchneeAudioError catch (e) {
      failures.add((index: i, error: e));
    }
  }
  return (
    result:
        AlignmentResult(aligned: aligned, overlaps: detectOverlaps(externals)),
    failures:
        List<({int index, SchneeAudioError error})>.unmodifiable(failures),
  );
}

/// Restores every segment in [externals] to the source clock via [map],
/// preserving order, text, segmentId and metadata.
///
/// All-or-nothing: the first out-of-range segment throws
/// [FormatMismatchError]. Use [alignSegmentsLenient] when per-segment
/// failure isolation is preferred.
AlignmentResult alignSegments(TimeMap map, List<ExternalSegment> externals) {
  final aligned = <AlignedSegment>[];
  for (final ext in externals) {
    final restored = restoreDerivedRange(map, ext.derivedStart, ext.derivedEnd);
    aligned.add(AlignedSegment(
      text: ext.text,
      sourceStart: restored.sourceStart,
      sourceEnd: restored.sourceEnd,
      gapCrossed: restored.gapCrossed,
      isAmbiguous: restored.isAmbiguous,
      segmentId: ext.segmentId,
      metadata: ext.metadata,
    ));
  }
  return AlignmentResult(aligned: aligned, overlaps: detectOverlaps(externals));
}
