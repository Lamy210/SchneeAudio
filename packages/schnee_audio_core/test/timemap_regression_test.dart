import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

VadSegment seg(int s, int e) => VadSegment(
    startSample: s, endSample: e, confidence: 0.9, isLowConfidence: false);

/// TimeMap coordinate-restoration regression tests.
///
/// Expected values below are computed independently in each test
/// from the documented floor rule
/// `source = entry.sourceStart + floor((d - entry.derivedStart) *
/// sourceRate / derivedRate)`, written out as literal integer
/// arithmetic — NOT by reusing restore internals, and never by
/// naive addition of removed-sample offsets (which is wrong under
/// rate conversion and across holes).
void main() {
  group('48k -> 16k with silence removal', () {
    // Speech [4800,52800) and [100800,148800) at 48kHz; the 48000-
    // sample gap between them exceeds the 24000 threshold and is
    // deleted. Each run is 48000 source -> 16000 derived samples.
    final result = compactVadSegments(
      [seg(4800, 52800), seg(100800, 148800)],
      maxSilenceGapSamples: 24000,
      sourceSampleRate: 48000,
      derivedSampleRate: 16000,
    );
    final map = result.toTimeMap(
      sourceStreamId: 's1',
      sourceFormatRevision: 1,
      sourceSampleRate: 48000,
      derivedSampleRate: 16000,
    );

    test('structure: two entries, deleted gap counted', () {
      expect(result.entries, hasLength(2));
      expect(result.gapCount, 1);
      expect(result.removedSamples, 48000);
      expect(result.entries[1].derivedStart, 16000);
      expect(result.entries[1].sourceStart, 100800);
    });

    test('run boundary and mid-run positions restore exactly', () {
      // Independent expectations:
      // d=8000  (run1): 4800 + (8000*48000)~/16000 = 4800+24000.
      expect(restoreDerivedPosition(map, 8000), 4800 + 24000);
      // d=16000 (run2 start): 100800 exactly (not 16000+4800).
      expect(restoreDerivedPosition(map, 16000), 100800);
      // d=24000 (run2 mid): 100800 + (8000*48000)~/16000.
      expect(restoreDerivedPosition(map, 24000), 100800 + 24000);
      // d=15999 (run1 last): 4800 + (15999*48000)~/16000 = 4800+47997.
      expect(restoreDerivedPosition(map, 15999), 4800 + 47997);
    });

    test('naive derived+offset addition would be wrong (guard)', () {
      // The whole point: derived position + removed offset is NOT
      // the source position under 3:1 rate conversion.
      expect(restoreDerivedPosition(map, 24000), isNot(equals(24000 + 4800)));
    });

    test('range crossing the deleted gap is ambiguous', () {
      final r = restoreDerivedRange(map, 15999, 16001);
      expect(r.sourceStart, 4800 + 47997);
      expect(r.sourceEnd, 100800 + 3);
      expect(r.gapCrossed, 1);
      expect(r.isAmbiguous, isTrue);
    });
  });

  group('44.1k -> 16k rational rate', () {
    // Runs of 44100 source samples -> exactly 16000 derived each.
    final result = compactVadSegments(
      [seg(4410, 48510), seg(92610, 136710)],
      maxSilenceGapSamples: 10000,
      sourceSampleRate: 44100,
      derivedSampleRate: 16000,
    );
    final map = result.toTimeMap(
      sourceStreamId: 's2',
      sourceFormatRevision: 1,
      sourceSampleRate: 44100,
      derivedSampleRate: 16000,
    );

    test('boundary and mid-run restore with 441/160 ratio', () {
      expect(result.entries[1].derivedStart, 16000);
      expect(restoreDerivedPosition(map, 16000), 92610);
      // mid run2: 92610 + (8000*44100)~/16000 = 92610 + 22050.
      expect(restoreDerivedPosition(map, 24000), 92610 + 22050);
      // run1 d=15999: 4410 + (15999*44100)~/16000.
      expect(
          restoreDerivedPosition(map, 15999), 4410 + (15999 * 44100) ~/ 16000);
      // run1 d=1: 4410 + 44100~/16000 = 4410+2.
      expect(restoreDerivedPosition(map, 1), 4410 + 44100 ~/ 16000);
    });
  });

  group('hole (missing source region) at same rate', () {
    // Source positions: run1 [0,48000), HOLE [48000,96000) never
    // captured, run2 [96000,144000). Derived clock is contiguous:
    // [0,48000) + [48000,96000).
    final result = CompactionResult(
      entries: [
        TimeMapEntry(
            derivedStart: 0,
            derivedEnd: 48000,
            sourceStart: 0,
            sourceEnd: 48000),
        TimeMapEntry(
            derivedStart: 48000,
            derivedEnd: 96000,
            sourceStart: 96000,
            sourceEnd: 144000,
            gapBefore: 48000),
      ],
      runs: [(start: 0, end: 48000), (start: 96000, end: 144000)],
      keptSamples: 96000,
      removedSamples: 48000,
      gapCount: 1,
    );
    final map = result.toTimeMap(
      sourceStreamId: 's3',
      sourceFormatRevision: 2,
      sourceSampleRate: 48000,
      derivedSampleRate: 48000,
    );

    test('positions after the hole restore across it', () {
      expect(restoreDerivedPosition(map, 47999), 47999);
      // First sample after the hole: derived 48000 -> source 96000,
      // NOT 48000 (inside the hole) as naive addition would give.
      expect(restoreDerivedPosition(map, 48000), 96000);
      expect(restoreDerivedPosition(map, 95999), 143999);
    });

    test('range spanning the hole reports the gap', () {
      final r = restoreDerivedRange(map, 47990, 48010);
      expect(r.sourceStart, 47990);
      expect(r.sourceEnd, 96010);
      expect(r.gapCrossed, 1);
      expect(r.isAmbiguous, isTrue);
    });
  });

  group('resampler delay is provenance metadata only', () {
    final result = compactVadSegments(
      [seg(4800, 52800), seg(100800, 148800)],
      maxSilenceGapSamples: 24000,
      sourceSampleRate: 48000,
      derivedSampleRate: 16000,
    );
    TimeMap withDelay(int d) => result.toTimeMap(
          sourceStreamId: 's1',
          sourceFormatRevision: 1,
          sourceSampleRate: 48000,
          derivedSampleRate: 16000,
          resamplerDelaySamples: d,
        );

    test('restore results are identical for any declared delay', () {
      for (final d in [0, 1, 999, 16000]) {
        final m = withDelay(d);
        expect(restoreDerivedPosition(m, 8000), 4800 + 24000);
        expect(restoreDerivedPosition(m, 24000), 100800 + 24000);
      }
    });
  });
}
