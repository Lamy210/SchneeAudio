/// Non-destructive silence compaction driven by VAD segments (OPT-01/02).
///
/// Rules (docs/design/pipeline-and-timemap.md Section 1):
/// - Low-confidence segments (`isLowConfidence`) are always kept
///   (conservative retention; their removal is the application's call).
///   The single documented exception is a run below one derived sample
///   when every run is tiny (see compactVadSegments).
/// - Only gaps between kept speech longer than [maxSilenceGapSamples]
///   are deleted. Shorter gaps are kept inside the same run, so speech
///   boundaries cannot be clipped by an aggressive threshold.
/// - Overlapping/adjacent input segments are union-merged after sorting.
/// - The source audio is never modified: this produces TimeMap entries
///   and statistics only. Copying samples is the caller's job using the
///   resulting runs (see [CompactionResult.runs]).
/// - Derived lengths use the fixed floor rule
///   `floor(sourceLen * derivedRate / sourceRate)` with no exceptions:
///   a run is never expanded to 1 derived sample.
/// - `removedSamples` counts deleted inter-run gaps plus dropped tiny
///   runs lying outside the kept span. Leading/trailing silence
///   outside the segment list is not counted.
library;

import '../contracts.dart';
import '../pipeline_types.dart';

/// Result of compacting VAD segments.
class CompactionResult {
  /// TimeMap-ready entries, sorted by derivedStart, contiguous in the
  /// derived clock starting at 0.
  final List<TimeMapEntry> entries;

  /// Kept source runs `[start, end)` per entry, in source order.
  /// Runs include short (< threshold) silences between speech segments.
  final List<({int start, int end})> runs;

  /// Total kept source samples (sum of run lengths).
  final int keptSamples;

  /// Total source samples removed: inter-run gaps over threshold plus
  /// dropped tiny runs outside the kept span (no double counting).
  final int removedSamples;

  /// Number of deleted gaps between runs.
  final int gapCount;

  /// Validates that entries/runs/keptSamples correspond 1:1.
  factory CompactionResult({
    required List<TimeMapEntry> entries,
    required List<({int start, int end})> runs,
    required int keptSamples,
    required int removedSamples,
    required int gapCount,
  }) {
    if (entries.length != runs.length) {
      throw ArgumentError('entries (${entries.length}) and runs '
          '(${runs.length}) must correspond 1:1');
    }
    for (var i = 0; i < entries.length; i++) {
      if (entries[i].sourceStart != runs[i].start ||
          entries[i].sourceEnd != runs[i].end) {
        throw ArgumentError('entry $i source range '
            '[${entries[i].sourceStart}, ${entries[i].sourceEnd}) does '
            'not match run $i [${runs[i].start}, ${runs[i].end})');
      }
    }
    final keptFromRuns = runs.fold<int>(0, (a, r) => a + (r.end - r.start));
    if (keptSamples != keptFromRuns) {
      throw ArgumentError.value(keptSamples, 'keptSamples',
          'must equal total run length $keptFromRuns');
    }
    if (removedSamples < 0 || gapCount < 0) {
      throw ArgumentError('removedSamples and gapCount must be >= 0');
    }
    return CompactionResult._internal(
      entries: List<TimeMapEntry>.unmodifiable(entries),
      runs: List<({int start, int end})>.unmodifiable(runs),
      keptSamples: keptSamples,
      removedSamples: removedSamples,
      gapCount: gapCount,
    );
  }

  CompactionResult._internal({
    required this.entries,
    required this.runs,
    required this.keptSamples,
    required this.removedSamples,
    required this.gapCount,
  });

  /// Builds a [TimeMap] for these entries (delay is metadata, see
  /// core-contracts.md Section 3.2.1).
  TimeMap toTimeMap({
    required String sourceStreamId,
    required int sourceFormatRevision,
    required int sourceSampleRate,
    required int derivedSampleRate,
    int resamplerDelaySamples = 0,
    String? inputDigest,
    int revision = 1,
  }) {
    return TimeMap(
      entries: entries,
      sourceStreamId: sourceStreamId,
      sourceFormatRevision: sourceFormatRevision,
      sourceSampleRate: sourceSampleRate,
      derivedSampleRate: derivedSampleRate,
      resamplerDelaySamples: resamplerDelaySamples,
      inputDigest: inputDigest,
      revision: revision,
    );
  }
}

/// Merges [segments] (any order, overlaps allowed) into sorted,
/// disjoint, half-open source runs.
List<({int start, int end})> mergeVadRuns(List<VadSegment> segments) {
  if (segments.isEmpty) {
    return const [];
  }
  final sorted = [...segments]..sort((a, b) {
      final byStart = a.startSample.compareTo(b.startSample);
      return byStart != 0 ? byStart : a.endSample.compareTo(b.endSample);
    });
  final runs = <({int start, int end})>[];
  var curStart = sorted.first.startSample;
  var curEnd = sorted.first.endSample;
  for (var i = 1; i < sorted.length; i++) {
    final seg = sorted[i];
    if (seg.startSample <= curEnd) {
      if (seg.endSample > curEnd) {
        curEnd = seg.endSample;
      }
    } else {
      runs.add((start: curStart, end: curEnd));
      curStart = seg.startSample;
      curEnd = seg.endSample;
    }
  }
  runs.add((start: curStart, end: curEnd));
  return List<({int start, int end})>.unmodifiable(runs);
}

/// For each merged speech run, whether any segment overlapping it is
/// low-confidence (must-keep per contract Section 9.1).
List<bool> _lowConfidenceFlags(
    List<VadSegment> segments, List<({int start, int end})> merged) {
  final flags = List<bool>.filled(merged.length, false);
  for (final seg in segments) {
    if (!seg.isLowConfidence) {
      continue;
    }
    for (var i = 0; i < merged.length; i++) {
      if (seg.startSample < merged[i].end && merged[i].start < seg.endSample) {
        flags[i] = true;
        break;
      }
    }
  }
  return flags;
}

/// Compacts [segments] by deleting inter-speech gaps longer than
/// [maxSilenceGapSamples] (source samples; PoC-calibrated, no default).
///
/// All segments are kept, including low-confidence ones; only the
/// silences *between* them are candidates for deletion. A gap exactly
/// equal to the threshold is kept (deletion is strictly greater).
///
/// Tiny-run rule: a run whose derived length floors to 0 cannot form a
/// valid entry. Normal tiny runs are excluded (counted in
/// `removedSamples` only outside the kept span, never double-counted).
/// Low-confidence tiny runs are merged into the neighbouring kept run.
/// If every run is tiny, the result is empty (documented exception:
/// sub-derived-sample speech cannot be represented without breaking
/// the fixed floor rule).
CompactionResult compactVadSegments(
  List<VadSegment> segments, {
  required int maxSilenceGapSamples,
  required int sourceSampleRate,
  required int derivedSampleRate,
}) {
  if (maxSilenceGapSamples < 0) {
    throw ArgumentError.value(
        maxSilenceGapSamples, 'maxSilenceGapSamples', 'must be non-negative');
  }
  if (sourceSampleRate <= 0 || derivedSampleRate <= 0) {
    throw ArgumentError('sample rates must be positive');
  }
  final merged = mergeVadRuns(segments);
  if (merged.isEmpty) {
    return CompactionResult(
      entries: const [],
      runs: const [],
      keptSamples: 0,
      removedSamples: 0,
      gapCount: 0,
    );
  }

  // Group merged speech into runs: a gap over the threshold starts a
  // new run; shorter gaps are kept inside the current run.
  final lowByRun = _lowConfidenceFlags(segments, merged);
  final grouped = <({int start, int end, bool hasLowConfidence})>[];
  var runStart = merged.first.start;
  var runEnd = merged.first.end;
  var runLow = lowByRun.first;
  for (var i = 1; i < merged.length; i++) {
    final gap = merged[i].start - runEnd;
    if (gap > maxSilenceGapSamples) {
      grouped.add((start: runStart, end: runEnd, hasLowConfidence: runLow));
      runStart = merged[i].start;
      runLow = false;
    }
    runEnd = merged[i].end;
    runLow = runLow || lowByRun[i];
  }
  grouped.add((start: runStart, end: runEnd, hasLowConfidence: runLow));

  // Tiny-run handling (see doc comment).
  final runs = <({int start, int end})>[];
  final droppedTiny = <({int start, int end})>[];
  ({int start, int end})? pendingPrepend;
  for (final run in grouped) {
    final len = run.end - run.start;
    final derivedLen0 = (len * derivedSampleRate) ~/ sourceSampleRate;
    if (derivedLen0 >= 1) {
      if (pendingPrepend != null) {
        runs.add((start: pendingPrepend.start, end: run.end));
        pendingPrepend = null;
      } else {
        runs.add((start: run.start, end: run.end));
      }
    } else if (run.hasLowConfidence) {
      if (runs.isNotEmpty) {
        final prev = runs.removeLast();
        runs.add((start: prev.start, end: run.end));
      } else if (pendingPrepend != null) {
        pendingPrepend = (start: pendingPrepend.start, end: run.end);
      } else {
        pendingPrepend = (start: run.start, end: run.end);
      }
    } else {
      droppedTiny.add((start: run.start, end: run.end));
    }
  }
  if (pendingPrepend != null && runs.isEmpty) {
    droppedTiny.add(pendingPrepend);
  }
  // Count dropped tiny samples only outside the kept span; middle
  // ones are already inside inter-run gaps (no double counting).
  var removed = 0;
  for (final d in droppedTiny) {
    final outsideSpan =
        runs.isEmpty || d.end <= runs.first.start || d.start >= runs.last.end;
    if (outsideSpan) {
      removed += d.end - d.start;
    }
  }

  final entries = <TimeMapEntry>[];
  var kept = 0;
  var derivedPos = 0;
  for (var i = 0; i < runs.length; i++) {
    final run = runs[i];
    final sourceLen = run.end - run.start;
    kept += sourceLen;
    final derivedLen = (sourceLen * derivedSampleRate) ~/ sourceSampleRate;
    int? gapBefore;
    if (i > 0) {
      final gap = run.start - runs[i - 1].end;
      removed += gap;
      gapBefore = gap > 0 ? gap : null;
    }
    // First entry: gapBefore stays null (leading silence is outside
    // the between-entry gap definition; TimeMap enforces this).
    entries.add(TimeMapEntry(
      derivedStart: derivedPos,
      derivedEnd: derivedPos + derivedLen,
      sourceStart: run.start,
      sourceEnd: run.end,
      gapBefore: gapBefore,
    ));
    derivedPos += derivedLen;
  }
  return CompactionResult(
    entries: entries,
    runs: runs,
    keptSamples: kept,
    removedSamples: removed,
    gapCount: runs.isEmpty ? 0 : runs.length - 1,
  );
}
