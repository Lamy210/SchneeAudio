import 'dart:math' as math;

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

/// Unit vector at [deg] degrees (2-D embedding for exact cosines).
List<double> atAngle(double deg) {
  final rad = deg * math.pi / 180.0;
  return [math.cos(rad), math.sin(rad)];
}

SpeakerEmbedding item(
  double deg,
  int start,
  int end, {
  String modelId = 'model-a',
  String speakerId = 'prov',
  double? confidence = 0.9,
  bool isOverlap = false,
}) {
  return SpeakerEmbedding(
    result: SpeakerResult(
      speakerId: speakerId,
      startPosition: start,
      endPosition: end,
      confidence: confidence,
      modelId: modelId,
      processingRevision: 1,
      isOverlap: isOverlap,
    ),
    embedding: atAngle(deg),
  );
}

void main() {
  group('clusterSpeakersAhc', () {
    test('two speakers merge within, split across', () {
      final out = clusterSpeakersAhc(
        [
          item(0, 0, 100),
          item(85, 200, 300),
          item(8, 400, 500),
          item(78, 600, 700),
        ],
        similarityThreshold: 0.5,
      );
      expect(out.map((r) => r.speakerId), ['spk-1', 'spk-2', 'spk-1', 'spk-2']);
      expect(out.every((r) => r.processingRevision == 2), isTrue);
    });

    test('average merges chain that complete linkage rejects', () {
      // angles 0/20/66: cos 0-20=.940, 20-66=.695, 0-66=.407.
      // average(C,{A,B}) = (.407+.695)/2 = .551 >= .5 -> merge.
      // complete = min = .407 < .5 -> no merge.
      final items = [item(0, 0, 100), item(20, 200, 300), item(66, 400, 500)];
      final avg = clusterSpeakersAhc(items, similarityThreshold: 0.5);
      expect(avg.map((r) => r.speakerId).toSet(), hasLength(1));
      final complete = clusterSpeakersAhc(items,
          similarityThreshold: 0.5, linkage: AhcLinkage.complete);
      expect(complete.map((r) => r.speakerId).toSet(), hasLength(2));
    });

    test('cannot-link: time-overlapping items never merge', () {
      final out = clusterSpeakersAhc(
        [item(0, 0, 500), item(4, 200, 600)],
        similarityThreshold: 0.5,
      );
      expect(out[0].speakerId, isNot(out[1].speakerId));
    });

    test('cross-model embeddings never merge', () {
      final out = clusterShim([
        item(0, 0, 100),
        item(2, 200, 300, modelId: 'model-b'),
      ]);
      expect(out[0].speakerId, isNot(out[1].speakerId));
    });

    test('unknown / overlap / null-confidence stay UNKNOWN', () {
      final out = clusterSpeakersAhc(
        [
          item(0, 0, 100),
          item(1, 200, 300, speakerId: SpeakerResult.unknownSpeakerId),
          item(2, 400, 500, isOverlap: true),
          item(3, 600, 700, confidence: null),
        ],
        similarityThreshold: 0.5,
      );
      expect(out[0].speakerId, 'spk-1');
      expect(out[1].speakerId, SpeakerResult.unknownSpeakerId);
      expect(out[2].speakerId, SpeakerResult.unknownSpeakerId);
      expect(out[3].speakerId, SpeakerResult.unknownSpeakerId);
    });

    test('blocked by overlapping UNKNOWN item (symmetric cannot-link)', () {
      // Item 2 overlaps the UNKNOWN item, so it cannot merge even
      // with the near-identical item 1.
      final out = clusterSpeakersAhc(
        [
          item(0, 0, 100),
          item(1, 200, 300),
          item(2, 250, 350, speakerId: SpeakerResult.unknownSpeakerId),
          item(80, 400, 500),
        ],
        similarityThreshold: 0.5,
      );
      expect(out[0].speakerId, isNot(out[1].speakerId));
      expect(out[1].speakerId, isNot(SpeakerResult.unknownSpeakerId));
    });

    test('chained cannot-link holds after merges (via non-head member)', () {
      // C overlaps only B. A-B and B-C tie at cos10=.985; the B-C
      // pair is cannot-linked, so A-B merges first, after which
      // {A,B} vs C is still forbidden through member B (not head).
      final out = clusterSpeakersAhc(
        [item(0, 0, 300), item(10, 400, 600), item(20, 500, 700)],
        similarityThreshold: 0.5,
      );
      expect(out[0].speakerId, out[1].speakerId);
      expect(out[2].speakerId, isNot(out[0].speakerId));
    });

    test('blocked singleton never joins later clusters', () {
      // Item 1 overlaps the UNKNOWN item, so it stays a permanent
      // singleton even though item 2 is near-identical (documented
      // symmetric-batch semantics; differs from the online version).
      final out = clusterSpeakersAhc(
        [
          item(30, 0, 100, speakerId: SpeakerResult.unknownSpeakerId),
          item(0, 50, 150),
          item(1, 200, 300),
        ],
        similarityThreshold: 0.5,
      );
      expect(out[0].speakerId, SpeakerResult.unknownSpeakerId);
      expect(out[1].speakerId, isNot(out[2].speakerId));
    });

    test('centroid linkage merges and respects model/dim boundaries', () {
      final items = [item(0, 0, 100), item(12, 200, 300), item(85, 400, 500)];
      final out = clusterSpeakersAhc(items,
          similarityThreshold: 0.5, linkage: AhcLinkage.centroid);
      expect(out.map((r) => r.speakerId), ['spk-1', 'spk-1', 'spk-2']);

      final crossModel = clusterSpeakersAhc(
        [item(0, 0, 100), item(5, 200, 300, modelId: 'model-b')],
        similarityThreshold: 0.5,
        linkage: AhcLinkage.centroid,
      );
      expect(crossModel[0].speakerId, isNot(crossModel[1].speakerId));

      final dimMismatch = clusterSpeakersAhc(
        [
          item(0, 0, 100),
          SpeakerEmbedding(
            result: SpeakerResult(
              speakerId: 'prov',
              startPosition: 200,
              endPosition: 300,
              confidence: 0.9,
              modelId: 'model-a',
              processingRevision: 1,
              isOverlap: false,
            ),
            embedding: const [1.0, 0.0, 0.0],
          ),
        ],
        similarityThreshold: 0.5,
        linkage: AhcLinkage.centroid,
      );
      expect(dimMismatch[0].speakerId, isNot(dimMismatch[1].speakerId));
    });

    test('threshold equality merges (>= semantics)', () {
      // cos([1,1],[1,0]) == 1/sqrt(2) exactly in double arithmetic;
      // threshold set to that value merges only under >=.
      SpeakerEmbedding vec(List<double> e, int start) => SpeakerEmbedding(
            result: SpeakerResult(
              speakerId: 'prov',
              startPosition: start,
              endPosition: start + 100,
              confidence: 0.9,
              modelId: 'model-a',
              processingRevision: 1,
              isOverlap: false,
            ),
            embedding: e,
          );
      final out = clusterSpeakersAhc(
        [
          vec(const [1.0, 1.0], 0),
          vec(const [1.0, 0.0], 200)
        ],
        similarityThreshold: 1 / math.sqrt(2),
      );
      expect(out[0].speakerId, out[1].speakerId);
    });

    test('ties resolve deterministically to earliest indices', () {
      // Exact floating-point tie: cos([1,0],[1,1]) == cos([1,1],[0,1])
      // == 1/sqrt(2) (identical arithmetic), cos([1,0],[0,1]) == 0.
      // Complete linkage at 0.7: the first merge decides the outcome;
      // earliest-indices tie-break merges (0,1), leaving 2 alone.
      // The opposite tie-break would give [spk-1, spk-2, spk-2].
      SpeakerEmbedding vec(List<double> e, int start) => SpeakerEmbedding(
            result: SpeakerResult(
              speakerId: 'prov',
              startPosition: start,
              endPosition: start + 100,
              confidence: 0.9,
              modelId: 'model-a',
              processingRevision: 1,
              isOverlap: false,
            ),
            embedding: e,
          );
      List<SpeakerResult> run() => clusterSpeakersAhc(
            [
              vec(const [1.0, 0.0], 0),
              vec(const [1.0, 1.0], 200),
              vec(const [0.0, 1.0], 400),
            ],
            similarityThreshold: 0.7,
            linkage: AhcLinkage.complete,
          );
      final out = run();
      expect(out.map((r) => r.speakerId), ['spk-1', 'spk-1', 'spk-2']);
      expect(run().map((r) => r.speakerId), out.map((r) => r.speakerId));
    });

    test('detectSpeakerChangePoints finds discontinuities', () {
      // angles 0, 5, 80, 85: only the 5->80 boundary (cos75=.26) is
      // below 0.5.
      final points = detectSpeakerChangePoints(
        [atAngle(0), atAngle(5), atAngle(80), atAngle(85)],
        threshold: 0.5,
      );
      expect(points, [2]);
      expect(detectSpeakerChangePoints([atAngle(0)], threshold: 0.5), isEmpty);
      expect(
          () => detectSpeakerChangePoints([
                atAngle(0),
                const [1.0, 0.0, 0.0]
              ], threshold: 0.5),
          throwsArgumentError);
      expect(
          () => detectSpeakerChangePoints([atAngle(0), atAngle(10)],
              threshold: 2.0),
          throwsArgumentError);
    });

    test('detectSpeakerChangePoints rejects zero vectors', () {
      expect(
          () => detectSpeakerChangePoints([
                atAngle(0),
                const [0.0, 0.0]
              ], threshold: 0.5),
          throwsArgumentError);
      expect(
          () => detectSpeakerChangePoints([
                const [0.0, 0.0]
              ], threshold: 0.5),
          throwsArgumentError);
      expect(
          () => detectSpeakerChangePoints([const <double>[]], threshold: 0.5),
          throwsArgumentError);
    });

    test('detectSpeakerChangePoints handles huge finite values', () {
      // 1e200 would overflow naive normSq to Inf -> NaN cosine.
      final points = detectSpeakerChangePoints(
        [
          const [1e200, 1e200],
          const [1e200, 1e200],
          const [-1e200, -1e200],
        ],
        threshold: 0.5,
      );
      expect(points, [2]);
    });

    test('invalid threshold rejected; empty input empty output', () {
      expect(
          () => clusterSpeakersAhc([item(0, 0, 1)], similarityThreshold: 1.5),
          throwsArgumentError);
      expect(
          () => clusterSpeakersAhc([item(0, 0, 1)],
              similarityThreshold: double.nan),
          throwsArgumentError);
      expect(clusterSpeakersAhc([], similarityThreshold: 0.5), isEmpty);
    });
  });
}

/// Small shim so the cross-model test reads clearly.
List<SpeakerResult> clusterShim(List<SpeakerEmbedding> items) {
  return clusterSpeakersAhc(items, similarityThreshold: 0.5);
}
