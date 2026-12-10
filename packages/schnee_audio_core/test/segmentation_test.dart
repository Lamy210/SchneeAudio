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

  group('expandSpeechRuns', () {
    test('pads, clips to total, merges overlaps', () {
      final out = expandSpeechRuns(
        [(start: 100, end: 200), (start: 500, end: 600)],
        padSamples: 50,
        totalSamples: 620,
      );
      expect(out, [(start: 50, end: 250), (start: 450, end: 620)]);
      final merged = expandSpeechRuns(
        [(start: 0, end: 100), (start: 150, end: 200)],
        padSamples: 60,
      );
      expect(merged, [(start: 0, end: 260)]);
    });

    test('zero-length runs stay empty; huge pad saturates', () {
      expect(
        expandSpeechRuns([(start: 100, end: 100)], padSamples: 50),
        isEmpty,
      );
      final huge = expandSpeechRuns(
        [(start: 10, end: 20)],
        padSamples: 9223372036854775807,
        totalSamples: 1000,
      );
      expect(huge, [(start: 0, end: 1000)]);
      final uncapped = expandSpeechRuns(
        [(start: 10, end: 20)],
        padSamples: 9223372036854775807,
      );
      expect(uncapped.single.start, 0);
      expect(uncapped.single.end, greaterThan(20));
    });

    test('zero pad is identity (modulo merge); invalid rejected', () {
      expect(
        expandSpeechRuns([(start: 10, end: 20)], padSamples: 0),
        [(start: 10, end: 20)],
      );
      expect(() => expandSpeechRuns([], padSamples: -1), throwsArgumentError);
      expect(() => expandSpeechRuns([(start: 5, end: 1)], padSamples: 0),
          throwsArgumentError);
    });
  });

  group('hysteresisSpeechRuns', () {
    test('onset/offset state machine across the dead band', () {
      // step=100 samples: .6 starts, .4 keeps (above offset .35),
      // .2 ends -> (100,300); .7 starts, .1 ends -> (400,500).
      final runs = hysteresisSpeechRuns(
        [0.0, 0.6, 0.4, 0.2, 0.7, 0.1],
        samplesPerStep: 100,
      );
      expect(runs, [(start: 100, end: 300), (start: 400, end: 500)]);
    });

    test('minSilence merges; minSpeech drops', () {
      final merged = hysteresisSpeechRuns(
        [0.0, 0.6, 0.4, 0.2, 0.7, 0.1],
        samplesPerStep: 100,
        minSilenceSamples: 150,
      );
      expect(merged, [(start: 100, end: 500)]);
      final dropped = hysteresisSpeechRuns(
        [0.0, 0.6, 0.4, 0.2, 0.7, 0.1],
        samplesPerStep: 100,
        minSpeechSamples: 150,
      );
      expect(dropped, [(start: 100, end: 300)]);
    });

    test('exact thresholds: onset starts, offset continues', () {
      final runs = hysteresisSpeechRuns(
        [0.5, 0.35, 0.34],
        samplesPerStep: 10,
      );
      expect(runs, [(start: 0, end: 20)]);
    });

    test('trailing run closed at stream end; empty input', () {
      expect(
        hysteresisSpeechRuns([0.9, 0.9], samplesPerStep: 10),
        [(start: 0, end: 20)],
      );
      expect(hysteresisSpeechRuns([], samplesPerStep: 10), isEmpty);
    });

    test('boundary equalities: gap==minSilence not merged, len==minSpeech kept',
        () {
      // runs (0,100) and (200,300) with step 100; gap=100.
      final probs = [0.9, 0.1, 0.9, 0.1];
      expect(
        hysteresisSpeechRuns(probs,
            samplesPerStep: 100, minSilenceSamples: 100),
        [(start: 0, end: 100), (start: 200, end: 300)],
      );
      expect(
        hysteresisSpeechRuns(probs, samplesPerStep: 100, minSpeechSamples: 100),
        [(start: 0, end: 100), (start: 200, end: 300)],
      );
      expect(
        hysteresisSpeechRuns(probs,
            samplesPerStep: 100, minSilenceSamples: 101),
        [(start: 0, end: 300)],
      );
    });

    test('onset==offset allowed; deadband-only stream yields no runs', () {
      expect(
        hysteresisSpeechRuns([0.4, 0.6, 0.4],
            samplesPerStep: 10, onsetThreshold: 0.5, offsetThreshold: 0.5),
        [(start: 10, end: 20)],
      );
      expect(
        hysteresisSpeechRuns([0.4, 0.4, 0.4], samplesPerStep: 10),
        isEmpty,
      );
    });

    test('negative min durations rejected', () {
      expect(
          () => hysteresisSpeechRuns([0.5],
              samplesPerStep: 10, minSpeechSamples: -1),
          throwsArgumentError);
      expect(
          () => hysteresisSpeechRuns([0.5],
              samplesPerStep: 10, minSilenceSamples: -1),
          throwsArgumentError);
    });

    test('invalid inputs rejected', () {
      expect(() => hysteresisSpeechRuns([0.5], samplesPerStep: 0),
          throwsArgumentError);
      expect(
          () => hysteresisSpeechRuns([0.5],
              samplesPerStep: 10, onsetThreshold: 0.3, offsetThreshold: 0.4),
          throwsArgumentError);
      expect(() => hysteresisSpeechRuns([double.nan], samplesPerStep: 10),
          throwsArgumentError);
      expect(() => hysteresisSpeechRuns([1.2], samplesPerStep: 10),
          throwsArgumentError);
      expect(() => hysteresisSpeechRuns([-0.1], samplesPerStep: 10),
          throwsArgumentError);
    });
  });
}
