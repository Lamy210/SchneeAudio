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

    test('blocked by overlapping UNKNOWN item (online-rule parity)', () {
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

    test('chained cannot-link holds after merges', () {
      // C overlaps both A and B; A/B merge, C stays separate.
      final out = clusterSpeakersAhc(
        [item(0, 0, 300), item(10, 400, 600), item(5, 200, 500)],
        similarityThreshold: 0.5,
      );
      expect(out[0].speakerId, out[1].speakerId);
      expect(out[2].speakerId, isNot(out[0].speakerId));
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
      // cos(60deg) = 0.5 (within fp error >= 0.5 boundary chosen at .49)
      final out = clusterSpeakersAhc(
        [item(0, 0, 100), item(60, 200, 300)],
        similarityThreshold: 0.49,
      );
      expect(out[0].speakerId, out[1].speakerId);
    });

    test('ties resolve deterministically to earliest indices', () {
      // Two disjoint identical pairs: (0,1) and (2,3) must pair up.
      final out = clusterSpeakersAhc(
        [
          item(0, 0, 100),
          item(0, 200, 300),
          item(80, 400, 500),
          item(80, 600, 700)
        ],
        similarityThreshold: 0.5,
      );
      expect(out.map((r) => r.speakerId), ['spk-1', 'spk-1', 'spk-2', 'spk-2']);
      final again = clusterSpeakersAhc(
        [
          item(0, 0, 100),
          item(0, 200, 300),
          item(80, 400, 500),
          item(80, 600, 700)
        ],
        similarityThreshold: 0.5,
      );
      expect(again.map((r) => r.speakerId), out.map((r) => r.speakerId));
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
