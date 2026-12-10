import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_ml/schnee_audio_ml.dart';
import 'package:test/test.dart';

const _hex = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

ModelManifest manifest() => ModelManifest(
      id: 'titanet-small',
      version: '1',
      sha256Hex: _hex,
      sizeBytes: 1234,
      licenseId: 'Apache-2.0',
    );

/// Fake extractor honoring the governor contract (test double).
class FakeExtractor implements EmbeddingExtractor {
  @override
  Future<List<double>?> extract({
    required Float32List samples16k,
    required GovernorLease lease,
    required CancellationToken token,
  }) async {
    token.throwIfCancelled();
    if (lease.isRevoked) return null;
    return [1.0, 0.0];
  }
}

void main() {
  group('ModelManifest', () {
    test('valid manifest verifies with matching size and digest', () {
      manifest().validate();
      manifest().verify(actualSizeBytes: 1234, computedSha256Hex: _hex);
    });

    test('structural defects rejected', () {
      expect(
          () => ModelManifest(
                  id: '',
                  version: '1',
                  sha256Hex: _hex,
                  sizeBytes: 1,
                  licenseId: 'Apache-2.0')
              .validate(),
          throwsA(isA<ModelManifestError>()));
      expect(
          () => ModelManifest(
                  id: 'm',
                  version: '1',
                  sha256Hex: 'XYZ',
                  sizeBytes: 1,
                  licenseId: 'Apache-2.0')
              .validate(),
          throwsA(isA<ModelManifestError>()));
      expect(
          () => ModelManifest(
                  id: 'm',
                  version: '1',
                  sha256Hex: _hex,
                  sizeBytes: 0,
                  licenseId: 'Apache-2.0')
              .validate(),
          throwsA(isA<ModelManifestError>()));
    });

    test('size/digest mismatch rejected', () {
      expect(
          () =>
              manifest().verify(actualSizeBytes: 999, computedSha256Hex: _hex),
          throwsA(isA<ModelManifestError>()));
      expect(
          () => manifest().verify(
              actualSizeBytes: 1234,
              computedSha256Hex:
                  'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff'),
          throwsA(isA<ModelManifestError>()));
    });
  });

  group('inference worker contract', () {
    test('revoked lease yields null (UNKNOWN), recording unaffected', () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1024)!;
      governor.cancelAllInferences();
      final emb = await FakeExtractor().extract(
        samples16k: Float32List(16000),
        lease: lease,
        token: SimpleCancellationToken(),
      );
      expect(emb, isNull);
      expect(lease.isRevoked, isTrue);
    });

    test('VadEngineResult segments use core hysteresis', () {
      final result = VadEngineResult(
        probabilities: Float32List.fromList([0.0, 0.9, 0.4, 0.1, 0.0]),
        hopSamples: 512,
      );
      final segs = result.segments();
      // onset .5 at step1, offset .35 ends at step3 -> (512, 1536);
      // length 1024 < minSpeech 4000 default -> dropped.
      expect(segs, isEmpty);
      final kept = result.segments(minSpeechSamples: 512);
      expect(kept, hasLength(1));
      expect(kept.single.startSample, 512);
      expect(kept.single.endSample, 1536);
    });
  });
}
