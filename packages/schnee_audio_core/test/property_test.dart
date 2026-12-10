import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

// Deterministic property-based tests for compaction/restoration
// invariants over seeded random VAD segment sets.

class Lcg {
  int _state;
  Lcg(this._state);
  int next() {
    _state = (_state * 6364136223846793005 + 1442695040888963407) &
        0x7FFFFFFFFFFFFFFF;
    return _state;
  }

  int nextInt(int bound) => next() % bound;
}

void main() {
  group('compaction invariants (seeded random)', () {
    test('entries contiguous, runs disjoint, accounting consistent', () {
      final rng = Lcg(2024);
      for (var trial = 0; trial < 200; trial++) {
        final segments = <VadSegment>[];
        var pos = 0;
        final count = rng.nextInt(20);
        for (var i = 0; i < count; i++) {
          pos += rng.nextInt(5000);
          final len = 1 + rng.nextInt(4000);
          segments.add(VadSegment(
            startSample: pos,
            endSample: pos + len,
            confidence: rng.nextInt(100) / 100,
            isLowConfidence: rng.nextInt(4) == 0,
          ));
          pos += len;
        }
        final result = compactVadSegments(
          segments,
          maxSilenceGapSamples: rng.nextInt(2000),
          sourceSampleRate: 48000,
          derivedSampleRate: 16000,
        );
        // Entries contiguous from 0 (also enforced by TimeMap factory).
        var derived = 0;
        for (final e in result.entries) {
          expect(e.derivedStart, derived);
          derived = e.derivedEnd;
        }
        // Runs sorted, disjoint, kept accounting exact.
        var keptSum = 0;
        for (var i = 0; i < result.runs.length; i++) {
          keptSum += result.runs[i].end - result.runs[i].start;
          if (i > 0) {
            expect(result.runs[i].start,
                greaterThanOrEqualTo(result.runs[i - 1].end));
          }
          expect(result.entries[i].sourceStart, result.runs[i].start);
          expect(result.entries[i].sourceEnd, result.runs[i].end);
        }
        expect(result.keptSamples, keptSum);
        expect(result.removedSamples, greaterThanOrEqualTo(0));
        // Every entry restores its own start exactly.
        if (result.entries.isNotEmpty) {
          final map = result.toTimeMap(
            sourceStreamId: 'prop',
            sourceFormatRevision: 1,
            sourceSampleRate: 48000,
            derivedSampleRate: 16000,
          );
          for (final e in result.entries) {
            final r = restoreDerivedRange(map, e.derivedStart, e.derivedEnd);
            expect(r.sourceStart, e.sourceStart);
            expect(r.sourceEnd, e.sourceEnd);
          }
        }
      }
    });
  });

  group('chunking coverage invariant (seeded random)', () {
    test('plans cover the span without holes and respect max length', () {
      final rng = Lcg(55);
      for (var trial = 0; trial < 100; trial++) {
        final spanEnd = 1000 + rng.nextInt(200000);
        final maxChunk = 500 + rng.nextInt(5000);
        final segments = <VadSegment>[];
        var pos = 0;
        while (pos < spanEnd) {
          pos += rng.nextInt(3000);
          final end = pos + rng.nextInt(3000);
          if (end <= spanEnd) {
            segments.add(VadSegment(
                startSample: pos,
                endSample: end,
                confidence: 0.9,
                isLowConfidence: false));
          }
          pos = end;
        }
        final plans = buildChunkPlans(
          sourceSpanStart: 0,
          sourceSpanEnd: spanEnd,
          maxChunkSamples: maxChunk,
          speechSegments: segments,
          overlapSamples: rng.nextInt(200) < maxChunk ? rng.nextInt(200) : 0,
        );
        expect(plans.first.sourceSpanStart, 0);
        expect(plans.last.sourceSpanEnd, spanEnd);
        for (var i = 0; i < plans.length; i++) {
          final p = plans[i];
          expect(
              p.sourceSpanEnd - p.sourceSpanStart, lessThanOrEqualTo(maxChunk),
              reason: 'trial $trial plan $i exceeds maxChunk');
          if (i > 0) {
            // Coverage: next start <= previous end (no holes).
            expect(p.sourceSpanStart,
                lessThanOrEqualTo(plans[i - 1].sourceSpanEnd),
                reason: 'hole before plan $i in trial $trial');
            expect(
                p.sourceSpanStart, greaterThan(plans[i - 1].sourceSpanStart));
          }
        }
      }
    });
  });
}
