/// TimeMap-based restoration from the derived clock to the source clock.
///
/// Rules (core-contracts.md Section 3.2.1 and
/// docs/design/pipeline-and-timemap.md Sections 2.3 and 3.2):
/// - Restoration is entry-relative piecewise conversion:
///   `s = entry.sourceStart + floor((d - entry.derivedStart) *
///    sourceSampleRate / derivedSampleRate)`.
/// - `resamplerDelaySamples` is provenance metadata only. It must NOT be
///   re-applied during restoration (double-correction prevention).
/// - A range covering a deleted gap reports `gapCrossed > 0` and
///   `isAmbiguous = true` instead of fabricating a precise mapping.
/// - Ranges outside every entry throw [FormatMismatchError].
/// - Restoration maps positions only; deleted audio is never recovered.
/// - End (exclusive) mapping: the floor formula is applied, then
///   clamped into `(sourceStart, entry.sourceEnd]`. A non-empty derived
///   range therefore never restores to an empty source range when the
///   source rate is lower (e.g. 1 derived sample at 48k from 16k source
///   would otherwise floor-collapse to zero length). Exact entry ends
///   map to exact source ends.
library;

import '../contracts.dart';

/// Result of restoring a derived range to the source clock.
class RestoredRange {
  /// Restored start sample frame index (source clock, inclusive).
  final int sourceStart;

  /// Restored end sample frame index (source clock, exclusive).
  final int sourceEnd;

  /// Number of deleted gaps (entries with `gapBefore != null`) crossed.
  /// 0 means the range lies within contiguous mapping.
  final int gapCrossed;

  /// True when the range crosses at least one deleted gap.
  bool get isAmbiguous => gapCrossed > 0;

  const RestoredRange({
    required this.sourceStart,
    required this.sourceEnd,
    required this.gapCrossed,
  });

  @override
  String toString() => 'RestoredRange([$sourceStart, $sourceEnd), '
      'gapCrossed=$gapCrossed, ambiguous=$isAmbiguous)';
}

int _restoreInEntry(
    TimeMapEntry entry, int derived, int sourceRate, int derivedRate) {
  return entry.sourceStart +
      ((derived - entry.derivedStart) * sourceRate) ~/ derivedRate;
}

/// Restores the derived range `[derivedStart, derivedEnd)` to source
/// sample frame indices using [map].
///
/// Throws [FormatMismatchError] if the range is empty/inverted or lies
/// (even partially) outside the mapped derived range.
RestoredRange restoreDerivedRange(
    TimeMap map, int derivedStart, int derivedEnd) {
  FormatMismatchError err(String message) => FormatMismatchError(
        message: message,
        streamId: map.sourceStreamId,
        formatRevision: map.sourceFormatRevision,
      );
  if (derivedStart < 0 || derivedStart >= derivedEnd) {
    throw err('invalid derived range [$derivedStart, $derivedEnd)');
  }
  final entries = map.entries;
  if (entries.isEmpty) {
    throw err('cannot restore from a TimeMap with no entries');
  }
  if (derivedStart < entries.first.derivedStart ||
      derivedEnd > entries.last.derivedEnd) {
    throw err('derived range [$derivedStart, $derivedEnd) is outside '
        'the mapped range [${entries.first.derivedStart}, '
        '${entries.last.derivedEnd})');
  }

  // Binary-search the entries containing derivedStart and the last
  // derived sample (derivedEnd - 1). Entry derivedEnds are strictly
  // increasing (TimeMap factory enforces contiguity from 0).
  int firstWithEndAtLeast(int value) {
    var lo = 0;
    var hi = entries.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (entries[mid].derivedEnd >= value) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  int firstWithEndAfter(int value) {
    var lo = 0;
    var hi = entries.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (entries[mid].derivedEnd > value) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  final startIndex = firstWithEndAfter(derivedStart);
  final endIndex = firstWithEndAtLeast(derivedEnd);
  final startEntry = entries[startIndex];
  final endEntry = entries[endIndex];

  final sourceStart = _restoreInEntry(
      startEntry, derivedStart, map.sourceSampleRate, map.derivedSampleRate);
  // Exact entry ends map to exact source ends (no floor off-by-one).
  final rawEnd = derivedEnd == endEntry.derivedEnd
      ? endEntry.sourceEnd
      : _restoreInEntry(
          endEntry, derivedEnd, map.sourceSampleRate, map.derivedSampleRate);
  // Clamp the exclusive end: a non-empty derived range never restores
  // to an empty source range, and never past its entry's source end.
  final sourceEnd = rawEnd <= sourceStart
      ? (sourceStart + 1 <= endEntry.sourceEnd
          ? sourceStart + 1
          : endEntry.sourceEnd)
      : (rawEnd > endEntry.sourceEnd ? endEntry.sourceEnd : rawEnd);

  if (sourceEnd <= sourceStart) {
    throw err('derived range [$derivedStart, $derivedEnd) maps to an '
        'empty source range [$sourceStart, $sourceEnd); the TimeMap '
        'entries are inconsistent with the sample-rate ratio');
  }

  var gapCrossed = 0;
  for (var i = startIndex + 1; i <= endIndex; i++) {
    if (entries[i].gapBefore != null) {
      gapCrossed++;
    }
  }
  return RestoredRange(
      sourceStart: sourceStart, sourceEnd: sourceEnd, gapCrossed: gapCrossed);
}

/// Restores a single derived sample position to the source clock.
/// Valid positions are `[first.derivedStart, last.derivedEnd)`;
/// the exclusive end position itself is out of range and throws.
int restoreDerivedPosition(TimeMap map, int derivedPosition) {
  return restoreDerivedRange(map, derivedPosition, derivedPosition + 1)
      .sourceStart;
}
