import 'dart:math' as math;

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

// Regressions for the Lane 5 independent review (H-1..H-3, M-2, M-3,
// M-6). Expectations are hand-computed from the documented rules.

VadSegment vad(int s, int e, {double c = 0.9, bool low = false}) => VadSegment(
    startSample: s, endSample: e, confidence: c, isLowConfidence: low);

void main() {
  group('H-1 compaction removedSamples double-count fix', () {
    test('middle tiny run is not double-counted', () {
      // runs: [0,300) kept, [1000,1002) tiny (floor 0), [2000,2300) kept.
      // Deleted source = 2000-300 = 1700 (tiny samples inside that gap).
      final r = compactVadSegments(
        [vad(0, 300), vad(1000, 1002), vad(2000, 2300)],
        maxSilenceGapSamples: 10,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      expect(r.runs, [(start: 0, end: 300), (start: 2000, end: 2300)]);
      expect(r.keptSamples, 600);
      expect(r.removedSamples, 1700);
      expect(r.entries[1].gapBefore, 1700);
    });
  });

  group('M-2 low-confidence tiny runs are kept by merging', () {
    test('tiny low-confidence run merges into previous kept run', () {
      final r = compactVadSegments(
        [vad(0, 300), vad(1000, 1002, c: 0.2, low: true), vad(2000, 2300)],
        maxSilenceGapSamples: 10,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      expect(r.runs, [(start: 0, end: 1002), (start: 2000, end: 2300)]);
      expect(r.entries, hasLength(2));
      expect(r.entries[1].gapBefore, 998);
    });

    test('all-tiny input is the documented empty exception', () {
      final r = compactVadSegments(
        [vad(0, 2, c: 0.2, low: true)],
        maxSilenceGapSamples: 10,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      expect(r.entries, isEmpty);
      expect(r.removedSamples, 2);
    });

    test('gap exactly at threshold is kept (deletion is strictly >)', () {
      final r = compactVadSegments(
        [vad(0, 100), vad(200, 300)],
        maxSilenceGapSamples: 100,
        sourceSampleRate: 48000,
        derivedSampleRate: 48000,
      );
      expect(r.runs, [(start: 0, end: 300)]);
    });
  });

  group('H-2 chunking near-target splits', () {
    test('dense 1-sample speech does not explode into tiny chunks', () {
      final segments = [
        for (var i = 0; i < 100; i += 3) vad(i, i + 1),
      ];
      final plans = buildChunkPlans(
        sourceSpanStart: 0,
        sourceSpanEnd: 100,
        maxChunkSamples: 40,
        speechSegments: segments,
      );
      // window [0,40): latest longest-gap midpoint in latter half = 38
      // window [38,78): = 77 ; then final chunk.
      expect(plans.map((p) => (p.sourceSpanStart, p.sourceSpanEnd)).toList(),
          [(0, 38), (38, 77), (77, 100)]);
      expect(plans.first.overlapSamples, 0);
    });

    test('recorded overlap is the actual rewind, first plan is 0', () {
      final plans = buildChunkPlans(
        sourceSpanStart: 0,
        sourceSpanEnd: 1000,
        maxChunkSamples: 400,
        speechSegments: [vad(0, 1000)],
        overlapSamples: 50,
      );
      expect(plans.map((p) => p.overlapSamples).toList(), [0, 50, 50]);
    });

    test('unsupported encodedFormat rejected (P0 pcm16 only)', () {
      expect(
          () => buildChunkPlans(
              sourceSpanStart: 0,
              sourceSpanEnd: 100,
              maxChunkSamples: 40,
              speechSegments: const [],
              encodedFormat: 'opus'),
          throwsA(isA<FormatMismatchError>()));
    });
  });

  group('H-3 adjacent-only overlap detection', () {
    test('exact adjacent pairs, counts and ranges', () {
      ExternalSegment e(int s, int en) =>
          ExternalSegment(text: 't', derivedStart: s, derivedEnd: en);
      final overlaps = detectOverlaps([
        e(0, 100),
        e(50, 150),
        e(60, 80),
        e(200, 300),
        e(200, 300),
      ]);
      expect(overlaps, hasLength(3));
      expect(
          overlaps.map((o) => o.type).toList(), ['partial', 'nested', 'full']);
      expect((overlaps[0].overlapStart, overlaps[0].overlapEnd), (50, 100));
      expect((overlaps[1].overlapStart, overlaps[1].overlapEnd), (60, 80));
      expect((overlaps[2].overlapStart, overlaps[2].overlapEnd), (200, 300));
    });
  });

  group('M-1 non-divisible entry end restoration', () {
    test('derived [0,3) -> source [0,10) exact end (not floor 9)', () {
      final map = TimeMap(
        entries: [
          TimeMapEntry(
              derivedStart: 0, derivedEnd: 3, sourceStart: 0, sourceEnd: 10)
        ],
        sourceStreamId: 's',
        sourceFormatRevision: 1,
        sourceSampleRate: 16000,
        derivedSampleRate: 48000,
      );
      final r = restoreDerivedRange(map, 0, 3);
      expect(r.sourceEnd, 10);
      expect(restoreDerivedPosition(map, 1), 0); // floor(1*16000/48000)
      expect(() => restoreDerivedPosition(map, 3),
          throwsA(isA<FormatMismatchError>()),
          reason: 'exclusive end position is out of range');
    });
  });

  group('L5-4 lenient alignment', () {
    test('per-segment failure isolation', () {
      final map = TimeMap(
        entries: [
          TimeMapEntry(
              derivedStart: 0, derivedEnd: 100, sourceStart: 0, sourceEnd: 100)
        ],
        sourceStreamId: 's',
        sourceFormatRevision: 1,
        sourceSampleRate: 16000,
        derivedSampleRate: 16000,
      );
      final out = alignSegmentsLenient(map, [
        ExternalSegment(text: 'ok1', derivedStart: 0, derivedEnd: 10),
        ExternalSegment(text: 'bad', derivedStart: 0, derivedEnd: 999),
        ExternalSegment(text: 'ok2', derivedStart: 20, derivedEnd: 30),
      ]);
      expect(out.result.aligned.map((a) => a.text).toList(), ['ok1', 'ok2']);
      expect(out.failures, hasLength(1));
      expect(out.failures.single.index, 1);
      expect(out.failures.single.error, isA<FormatMismatchError>());
    });
  });

  group('speaker M-3/M-4 rules', () {
    SpeakerEmbedding item(int s, int e, List<double> emb) => SpeakerEmbedding(
          result: SpeakerResult(
              speakerId: 'prov',
              startPosition: s,
              endPosition: e,
              confidence: 0.9,
              modelId: 'm',
              processingRevision: 1,
              isOverlap: false),
          embedding: emb,
        );

    test('competing clusters within margin stay UNKNOWN', () {
      // A=[1,0], B=[0,1], C=[0.8,0.6]: cosA=0.8 (threshold), cosB=0.6,
      // diff 0.2 < margin 0.25 -> ambiguous -> UNKNOWN.
      final out = integrateSpeakers(
        [
          item(0, 100, [1, 0]),
          item(200, 300, [0, 1]),
          item(400, 500, [0.8, 0.6])
        ],
        similarityThreshold: 0.8,
        ambiguousMargin: 0.25,
      );
      expect(out[2].speakerId, SpeakerResult.unknownSpeakerId);
    });

    test('representative drift characterization (first-member representative)',
        () {
      List<double> at(double deg) {
        final rad = deg * math.pi / 180;
        return [math.cos(rad), math.sin(rad)];
      }

      final out = integrateSpeakers(
        [item(0, 100, at(0)), item(200, 300, at(30)), item(400, 500, at(60))],
        similarityThreshold: 0.8,
        ambiguousMargin: 0.05,
      );
      // B joins A (cos 0.866); C vs representative A cos=0.5 -> new speaker.
      expect(out.map((r) => r.speakerId).toList(), ['spk-1', 'spk-1', 'spk-2']);
    });

    test('infinite ambiguousMargin rejected', () {
      expect(
          () => integrateSpeakers([
                item(0, 100, [1, 0])
              ], similarityThreshold: 0.8, ambiguousMargin: double.infinity),
          throwsArgumentError);
    });
  });

  group('linkage strategies (drift robustness)', () {
    SpeakerEmbedding itemAt(int start, double deg) {
      final rad = deg * math.pi / 180;
      return SpeakerEmbedding(
        result: SpeakerResult(
            speakerId: 'prov',
            startPosition: start,
            endPosition: start + 100,
            confidence: 0.9,
            modelId: 'm',
            processingRevision: 1,
            isOverlap: false),
        embedding: [math.cos(rad), math.sin(rad)],
      );
    }

    test('firstMember splits drift, centroid/average keep one speaker', () {
      final items = [itemAt(0, 0), itemAt(200, 30), itemAt(400, 60)];
      final first = integrateSpeakers(items,
          similarityThreshold: 0.65, ambiguousMargin: 0.05);
      expect(
          first.map((r) => r.speakerId).toList(), ['spk-1', 'spk-1', 'spk-2'],
          reason: 'cos(C@60, A@0)=0.5 < 0.65-0.05 band');
      final centroid = integrateSpeakers(items,
          similarityThreshold: 0.65,
          ambiguousMargin: 0.05,
          linkage: SpeakerLinkage.centroid);
      expect(centroid.map((r) => r.speakerId).toList(),
          ['spk-1', 'spk-1', 'spk-1'],
          reason: 'cos(C, centroid@15)=cos45=0.707 >= 0.65');
      final average = integrateSpeakers(items,
          similarityThreshold: 0.65,
          ambiguousMargin: 0.05,
          linkage: SpeakerLinkage.averagePairwise);
      expect(
          average.map((r) => r.speakerId).toList(), ['spk-1', 'spk-1', 'spk-1'],
          reason: 'mean(cos60-0=0.5, cos60-30=0.866)=0.683 >= 0.65');
    });
  });

  group('centroid degenerate fallback', () {
    test('opposite members summing to zero fall back to first member', () {
      SpeakerEmbedding item(int start, List<double> emb) => SpeakerEmbedding(
            result: SpeakerResult(
                speakerId: 'prov',
                startPosition: start,
                endPosition: start + 100,
                confidence: 0.9,
                modelId: 'm',
                processingRevision: 1,
                isOverlap: false),
            embedding: emb,
          );
      final out = integrateSpeakers(
        [
          item(0, [1, 0]),
          item(200, [-1, 0]),
          item(400, [0, 1])
        ],
        similarityThreshold: -1.0,
        ambiguousMargin: 0.0,
        linkage: SpeakerLinkage.centroid,
      );
      // B joins (cos=-1 >= -1); centroid of {A,B} is zero vector ->
      // fallback to A: cos(C,A)=0 >= -1 joins spk-1 (not invisible).
      expect(out.map((r) => r.speakerId).toList(), ['spk-1', 'spk-1', 'spk-1']);
    });
  });
}
