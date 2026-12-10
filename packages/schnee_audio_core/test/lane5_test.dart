import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

// Fixture basis: all positions are hand-computed sample indices.
// Rates: source 48000 -> derived 16000 (ratio 3:1) unless stated.

VadSegment vad(int start, int end,
        {double confidence = 0.9, bool low = false}) =>
    VadSegment(
        startSample: start,
        endSample: end,
        confidence: confidence,
        isLowConfidence: low);

TimeMap map048() => TimeMap(
      entries: [
        TimeMapEntry(
            derivedStart: 0, derivedEnd: 100, sourceStart: 0, sourceEnd: 300),
        TimeMapEntry(
            derivedStart: 100,
            derivedEnd: 200,
            sourceStart: 400,
            sourceEnd: 700,
            gapBefore: 100),
        TimeMapEntry(
            derivedStart: 200,
            derivedEnd: 300,
            sourceStart: 700,
            sourceEnd: 1000),
      ],
      sourceStreamId: 'mic',
      sourceFormatRevision: 1,
      sourceSampleRate: 48000,
      derivedSampleRate: 16000,
    );

void main() {
  group('TimeMap restore', () {
    test('within one entry uses floor ratio 3:1', () {
      final r = restoreDerivedRange(map048(), 10, 20);
      // sourceStart = 0 + floor(10*48000/16000)=30; end=60
      expect(r.sourceStart, 30);
      expect(r.sourceEnd, 60);
      expect(r.gapCrossed, 0);
      expect(r.isAmbiguous, isFalse);
    });

    test('exact entry end maps to exact source end', () {
      final r = restoreDerivedRange(map048(), 0, 100);
      expect(r.sourceStart, 0);
      expect(r.sourceEnd, 300);
    });

    test('crossing a deleted gap is ambiguous with gapCrossed=1', () {
      final r = restoreDerivedRange(map048(), 90, 110);
      // start in entry0: floor(90*3)=270
      expect(r.sourceStart, 270);
      // end in entry1: 400 + floor(10*3)=430
      expect(r.sourceEnd, 430);
      expect(r.gapCrossed, 1);
      expect(r.isAmbiguous, isTrue);
    });

    test('crossing a contiguous boundary is not ambiguous', () {
      final r = restoreDerivedRange(map048(), 190, 210);
      expect(r.gapCrossed, 0);
      expect(r.sourceStart, 400 + 90 * 3);
      expect(r.sourceEnd, 700 + 10 * 3);
    });

    test('out-of-range and empty ranges throw FormatMismatchError', () {
      expect(() => restoreDerivedRange(map048(), 0, 301),
          throwsA(isA<FormatMismatchError>()));
      expect(() => restoreDerivedRange(map048(), 300, 301),
          throwsA(isA<FormatMismatchError>()));
      expect(() => restoreDerivedRange(map048(), 50, 50),
          throwsA(isA<FormatMismatchError>()));
    });

    test('resamplerDelaySamples is not re-applied (no double correction)', () {
      final map = TimeMap(
        entries: [
          TimeMapEntry(
              derivedStart: 0,
              derivedEnd: 100,
              sourceStart: 0,
              sourceEnd: 1600),
        ],
        sourceStreamId: 'mic',
        sourceFormatRevision: 1,
        sourceSampleRate: 16000,
        derivedSampleRate: 16000,
        resamplerDelaySamples: 37,
      );
      final r = restoreDerivedRange(map, 10, 20);
      expect(r.sourceStart, 10, reason: 'delay 37 must not be subtracted');
      expect(r.sourceEnd, 20);
    });
  });

  group('compaction', () {
    test('large gaps removed, small gaps kept inside run', () {
      // speech [0,300) [350,600) gap50<=100 keep; [2000,2300) gap1400 remove
      final result = compactVadSegments(
        [vad(0, 300), vad(350, 600), vad(2000, 2300)],
        maxSilenceGapSamples: 100,
        sourceSampleRate: 48000,
        derivedSampleRate: 48000,
      );
      expect(result.runs, [(start: 0, end: 600), (start: 2000, end: 2300)]);
      expect(result.keptSamples, 900);
      expect(result.removedSamples, 1400);
      expect(result.gapCount, 1);
      expect(result.entries, hasLength(2));
      expect(result.entries[1].gapBefore, 1400);
      expect(result.entries[1].derivedStart, 600);
    });

    test('low-confidence segment is kept as its own run', () {
      final result = compactVadSegments(
        [vad(0, 100), vad(10000, 10100, confidence: 0.2, low: true)],
        maxSilenceGapSamples: 100,
        sourceSampleRate: 48000,
        derivedSampleRate: 48000,
      );
      expect(result.runs, hasLength(2));
      expect(result.entries[1].sourceStart, 10000);
    });

    test('unsorted overlapping segments are union-merged', () {
      final result = compactVadSegments(
        [vad(150, 300), vad(0, 200)],
        maxSilenceGapSamples: 0,
        sourceSampleRate: 48000,
        derivedSampleRate: 48000,
      );
      expect(result.runs, [(start: 0, end: 300)]);
    });

    test('derived lengths follow floor rule at 48k->16k', () {
      final result = compactVadSegments(
        [vad(0, 300), vad(1000, 1300)],
        maxSilenceGapSamples: 10,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      expect(result.entries[0].derivedEnd, 100); // 300/3
      expect(result.entries[1].derivedStart, 100);
      expect(result.entries[1].derivedEnd, 200);
    });

    test('empty input yields empty result', () {
      final result = compactVadSegments(
        [],
        maxSilenceGapSamples: 100,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      expect(result.entries, isEmpty);
      expect(result.keptSamples, 0);
    });

    test('leading silence is not an entry gap (first gapBefore is null)', () {
      final result = compactVadSegments(
        [vad(500, 800)],
        maxSilenceGapSamples: 100,
        sourceSampleRate: 48000,
        derivedSampleRate: 48000,
      );
      expect(result.entries.single.gapBefore, isNull);
      expect(result.removedSamples, 0,
          reason: 'leading silence is not an inter-run gap');
    });
  });

  group('adaptive chunking', () {
    test('splits at longest silence midpoint within window', () {
      // span 0..1000, max 400. speech [0,100) [300,500) [900,1000)
      // window [0,400]: gaps: 100..300 (mid200,len200) -> split 200
      // next start 200 (overlap 0): window [200,600]: gap 500..900 mid700>600
      //   no gap mid in window; last speech end in window = 500 -> split 500
      // next 500: remaining 500 > 400: window [500,900]: gap mid 700 -> split700
      // next 700: remaining 300 <=400 -> final [700,1000)
      final plans = buildChunkPlans(
        sourceSpanStart: 0,
        sourceSpanEnd: 1000,
        maxChunkSamples: 400,
        speechSegments: [vad(0, 100), vad(300, 500), vad(900, 1000)],
      );
      expect(plans.map((p) => (p.sourceSpanStart, p.sourceSpanEnd)).toList(), [
        (0, 200),
        (200, 500),
        (500, 700),
        (700, 1000),
      ]);
      expect(plans.first.encodedFormat, 'pcm16');
    });

    test('hard split fallback inside one long speech run', () {
      final plans = buildChunkPlans(
        sourceSpanStart: 0,
        sourceSpanEnd: 1000,
        maxChunkSamples: 400,
        speechSegments: [vad(0, 1000)],
      );
      expect(plans.map((p) => p.sourceSpanEnd).toList(), [400, 800, 1000]);
    });

    test('overlap rewinds next start but always progresses', () {
      final plans = buildChunkPlans(
        sourceSpanStart: 0,
        sourceSpanEnd: 1000,
        maxChunkSamples: 400,
        speechSegments: [vad(0, 1000)],
        overlapSamples: 50,
      );
      // [0,400) -> next 350 -> [350,750) -> next 700 -> [700,1000) (300 left)
      expect(plans.map((p) => (p.sourceSpanStart, p.sourceSpanEnd)).toList(),
          [(0, 400), (350, 750), (700, 1000)]);
    });

    test('invalid parameters rejected', () {
      expect(
          () => buildChunkPlans(
              sourceSpanStart: 0,
              sourceSpanEnd: 100,
              maxChunkSamples: 0,
              speechSegments: []),
          throwsArgumentError);
      expect(
          () => buildChunkPlans(
              sourceSpanStart: 0,
              sourceSpanEnd: 100,
              maxChunkSamples: 50,
              speechSegments: [],
              overlapSamples: 50),
          throwsArgumentError);
    });
  });

  group('alignment', () {
    test('text/id/metadata preserved byte-for-byte; gap flags set', () {
      final ext = ExternalSegment(
        text: 'こんにちは 世界',
        derivedStart: 90,
        derivedEnd: 110,
        segmentId: 'e1',
        metadata: {'provider': 'asr-x'},
      );
      final result = alignSegments(map048(), [ext]);
      final a = result.aligned.single;
      expect(a.text, 'こんにちは 世界');
      expect(a.segmentId, 'e1');
      expect(a.metadata, {'provider': 'asr-x'});
      expect(a.sourceStart, 270);
      expect(a.sourceEnd, 430);
      expect(a.gapCrossed, 1);
      expect(a.isAmbiguous, isTrue);
    });

    test('overlap detection: partial / nested / full', () {
      ExternalSegment e(int s, int en) =>
          ExternalSegment(text: 't', derivedStart: s, derivedEnd: en);
      final overlaps = detectOverlaps([
        e(0, 100), // overlaps next partially
        e(50, 150),
        e(60, 80), // nested in first (and second)
        e(200, 300),
        e(200, 300), // full duplicate
      ]);
      final types = overlaps.map((o) => o.type).toList();
      expect(types, containsAll(['partial', 'nested', 'full']));
      final partial = overlaps.firstWhere((o) => o.type == 'partial');
      expect(partial.overlapStart, 50);
      expect(partial.overlapEnd, 100);
    });

    test('out-of-range segment propagates FormatMismatchError', () {
      final ext = ExternalSegment(text: 'x', derivedStart: 0, derivedEnd: 9999);
      expect(() => alignSegments(map048(), [ext]),
          throwsA(isA<FormatMismatchError>()));
    });
  });

  group('speaker integration (P1 rules, threshold supplied by caller)', () {
    SpeakerEmbedding item(int start, int end, List<double> emb, String model,
            {String speaker = 'prov',
            double? confidence = 0.9,
            bool overlap = false}) =>
        SpeakerEmbedding(
          result: SpeakerResult(
            speakerId: speaker,
            startPosition: start,
            endPosition: end,
            confidence: confidence,
            modelId: model,
            processingRevision: 1,
            isOverlap: overlap,
          ),
          embedding: emb,
        );

    test('similar embeddings merge; dissimilar mint new speakers', () {
      // cos([1,0],[1,0])=1 merge; cos([1,0],[0,1])=0 new speaker
      final out = integrateSpeakers(
        [
          item(0, 100, [1, 0], 'm1'),
          item(200, 300, [1, 0.1], 'm1'),
          item(400, 500, [0, 1], 'm1'),
        ],
        similarityThreshold: 0.8,
        ambiguousMargin: 0.05,
      );
      expect(out[0].speakerId, 'spk-1');
      expect(out[1].speakerId, 'spk-1');
      expect(out[2].speakerId, 'spk-2');
      expect(out[1].processingRevision, 2);
    });

    test('cannot-link: overlapping interval never joins similar cluster', () {
      final out = integrateSpeakers(
        [
          item(0, 300, [1, 0], 'm1'),
          item(100, 200, [1, 0], 'm1'), // overlaps member, cos=1
        ],
        similarityThreshold: 0.8,
        ambiguousMargin: 0.05,
      );
      expect(out[1].speakerId, 'spk-2');
    });

    test('cross-model embeddings are never compared/merged', () {
      final out = integrateSpeakers(
        [
          item(0, 100, [1, 0], 'm1'),
          item(200, 300, [1, 0], 'm2'),
        ],
        similarityThreshold: 0.8,
        ambiguousMargin: 0.05,
      );
      expect(out[0].speakerId, 'spk-1');
      expect(out[1].speakerId, 'spk-2');
    });

    test('unknown / null-confidence / overlap inputs stay UNKNOWN', () {
      final out = integrateSpeakers(
        [
          item(0, 100, [1, 0], 'm1'),
          item(200, 300, [1, 0], 'm1', confidence: null),
          item(400, 500, [1, 0], 'm1', overlap: true),
        ],
        similarityThreshold: 0.8,
        ambiguousMargin: 0.05,
      );
      expect(out[1].speakerId, SpeakerResult.unknownSpeakerId);
      expect(out[2].speakerId, SpeakerResult.unknownSpeakerId);
    });

    test('ambiguous band keeps UNKNOWN instead of guessing', () {
      // cos([1,0],[0.75, sqrt(1-0.75^2)]) = 0.75, threshold 0.8 margin 0.1
      final b = [0.75, 0.6614378277661477];
      final out = integrateSpeakers(
        [
          item(0, 100, [1, 0], 'm1'),
          item(200, 300, b, 'm1'),
        ],
        similarityThreshold: 0.8,
        ambiguousMargin: 0.1,
      );
      expect(out[1].speakerId, SpeakerResult.unknownSpeakerId);
    });

    test('invalid embedding content rejected at construction', () {
      expect(() => item(0, 100, [double.nan], 'm1'), throwsArgumentError);
      expect(() => item(0, 100, [], 'm1'), throwsArgumentError);
    });
  });

  group('scale sanity (long inputs, functional not perf-claiming)', () {
    test('10k segments compact+align without error', () {
      final segments = [
        for (var i = 0; i < 10000; i++)
          vad(i * 4800, i * 4800 + 2400, confidence: 0.9),
      ];
      final result = compactVadSegments(
        segments,
        maxSilenceGapSamples: 480,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      expect(result.entries, hasLength(10000));
      final map = result.toTimeMap(
        sourceStreamId: 'long',
        sourceFormatRevision: 1,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      final ext = [
        for (var i = 0; i < 1000; i++)
          ExternalSegment(
              text: 's$i', derivedStart: i * 800, derivedEnd: i * 800 + 400),
      ];
      final aligned = alignSegments(map, ext);
      expect(aligned.aligned, hasLength(1000));
    });
  });
}
