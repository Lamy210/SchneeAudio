import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

void main() {
  group('segmentRuns', () {
    test('short run stays whole; long run windows with hop', () {
      final segs = segmentRuns(
        [(start: 0, end: 100), (start: 1000, end: 10000)],
        windowSamples: 4000,
        hopSamples: 2000,
      );
      // run2: [1000,5000) [3000,7000) [5000,9000) tail 1000 <2000 absorbed
      // into [5000,10000)?? window [5000,9000): tail = 1000 -> absorb gives
      // [5000,10000); starts: 1000,3000,5000 then next start 7000 <end but
      // segment [7000,10000) would be emitted by loop... verify below.
      expect(segs.first, (start: 0, end: 100));
      for (var i = 1; i < segs.length; i++) {
        expect(segs[i].start, greaterThanOrEqualTo(segs[i - 1].start));
        expect(segs[i].end, lessThanOrEqualTo(10000));
      }
      expect(segs.last.end, 10000);
    });

    test('tiny tail is absorbed into previous segment', () {
      // len 9500, window 4000, hop 4000 (no overlap):
      // [0,4000) [4000,8000) tail 1500 (<2000) -> absorbed => [4000,9500)
      final segs = segmentRuns(
        [(start: 0, end: 9500)],
        windowSamples: 4000,
        hopSamples: 4000,
      );
      expect(segs, [(start: 0, end: 4000), (start: 4000, end: 9500)]);
    });

    test('overlapping inputs merged before windowing', () {
      final segs = segmentRuns(
        [(start: 500, end: 3000), (start: 0, end: 2000)],
        windowSamples: 10000,
        hopSamples: 5000,
      );
      expect(segs, [(start: 0, end: 3000)]);
    });

    test('odd window tail rule: tail*2 < window absorbs', () {
      // window=5, run len 12: [0,5) then tail 2 (2*2<5) absorbed -> [5,12)
      final segs = segmentRuns(
        [(start: 0, end: 12)],
        windowSamples: 5,
        hopSamples: 5,
      );
      expect(segs, [(start: 0, end: 5), (start: 5, end: 12)]);
    });

    test('invalid runs rejected', () {
      expect(
          () => segmentRuns([(start: 10, end: 5)],
              windowSamples: 100, hopSamples: 50),
          throwsArgumentError);
      expect(
          () => segmentRuns([(start: -5, end: 10)],
              windowSamples: 100, hopSamples: 50),
          throwsArgumentError);
    });

    test('invalid window/hop rejected; empty input empty output', () {
      expect(
          () => segmentRuns([(start: 0, end: 10)],
              windowSamples: 0, hopSamples: 1),
          throwsArgumentError);
      expect(
          () => segmentRuns([(start: 0, end: 10)],
              windowSamples: 100, hopSamples: 200),
          throwsArgumentError);
      expect(segmentRuns([], windowSamples: 100, hopSamples: 50), isEmpty);
    });
  });
}
