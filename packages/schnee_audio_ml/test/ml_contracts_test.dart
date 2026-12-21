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
      frontendId: 'nemo-titanet-v1',
    );

InferenceChunk chunk(int n) => InferenceChunk(
      samples16k: Float32List(n),
      streamId: 'stream-1',
      formatRevision: 1,
      baseSamplePosition: 0,
    );

/// Fakes implementing the documented cancellation table:
/// token first (throw), then lease (throw for VAD, null for embedding).
class FakeExtractor implements EmbeddingExtractor {
  @override
  String get modelId => 'fake-model';

  @override
  Future<EmbeddingResult?> extract({
    required InferenceChunk chunk,
    required GovernorLease lease,
    required CancellationToken token,
  }) async {
    token.throwIfCancelled();
    if (lease.isRevoked) return null;
    if (chunk.samples16k.length < 320) return null;
    return EmbeddingResult(
        modelId: modelId,
        modelVersion: '1',
        weightsSha256:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        frontendId: 'nemo-titanet-v1',
        vector: const [1.0, 0.0],
        streamId: chunk.streamId,
        formatRevision: chunk.formatRevision,
        baseSamplePosition: chunk.baseSamplePosition,
        sampleCount: chunk.samples16k.length);
  }
}

class FakeVad implements VadEngine {
  @override
  String get modelId => 'fake-vad';

  @override
  Future<VadEngineResult> detect({
    required InferenceChunk chunk,
    required int hopSamples,
    required GovernorLease lease,
    required CancellationToken token,
  }) async {
    token.throwIfCancelled();
    if (lease.isRevoked) {
      throw CancellationError(
          message: 'lease revoked',
          streamId: chunk.streamId,
          formatRevision: chunk.formatRevision);
    }
    // Stub pattern tiled to the chunk length (documented fake:
    // probabilities are not derived from audio content).
    final steps = (chunk.samples16k.length / hopSamples).ceil();
    const pattern = [0.0, 0.9, 0.4, 0.1, 0.0];
    return VadEngineResult(
        probabilities: [
          for (var i = 0; i < steps; i++) pattern[i % pattern.length]
        ],
        hopSamples: hopSamples,
        streamId: chunk.streamId,
        formatRevision: chunk.formatRevision,
        baseSamplePosition: chunk.baseSamplePosition,
        modelId: 'fake-vad');
  }
}

void main() {
  group('ModelManifest', () {
    test('valid manifest verifies with matching size and digest', () {
      manifest().validate();
      manifest().verify(actualSizeBytes: 1234, computedSha256Hex: _hex);
      // Uppercase computed digest is normalized.
      manifest()
          .verify(actualSizeBytes: 1234, computedSha256Hex: _hex.toUpperCase());
    });

    test('structural defects rejected', () {
      for (final m in [
        ModelManifest(
            id: ' ',
            version: '1',
            sha256Hex: _hex,
            sizeBytes: 1,
            licenseId: 'Apache-2.0',
            frontendId: 'f'),
        ModelManifest(
            id: 'm',
            version: '1',
            sha256Hex: 'XYZ',
            sizeBytes: 1,
            licenseId: 'Apache-2.0',
            frontendId: 'f'),
        ModelManifest(
            id: 'm',
            version: '1',
            sha256Hex: _hex,
            sizeBytes: 0,
            licenseId: 'Apache-2.0',
            frontendId: 'f'),
      ]) {
        expect(() => m.validate(), throwsA(isA<ModelManifestError>()));
      }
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
    test('revoked lease: embedding null, VAD throws, recording safe', () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1024)!;
      governor.cancelAllInferences();
      expect(lease.isRevoked, isTrue);
      final emb = await FakeExtractor().extract(
        chunk: chunk(16000),
        lease: lease,
        token: SimpleCancellationToken(),
      );
      expect(emb, isNull);
      await expectLater(
        FakeVad().detect(
          chunk: chunk(16000),
          hopSamples: 512,
          lease: lease,
          token: SimpleCancellationToken(),
        ),
        throwsA(isA<CancellationError>()),
      );
    });

    test('cancelled token wins over revoked lease (both throw)', () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      governor.cancelAllInferences();
      final token = SimpleCancellationToken()..cancel();
      await expectLater(
        FakeExtractor()
            .extract(chunk: chunk(16000), lease: lease, token: token),
        throwsA(isA<CancellationError>()),
      );
    });

    test('embedding result carries modelId and validated vector', () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      final res = await FakeExtractor().extract(
        chunk: chunk(16000),
        lease: lease,
        token: SimpleCancellationToken(),
      );
      expect(res!.modelId, 'fake-model');
      expect(res.streamId, 'stream-1');
      expect(res.baseSamplePosition, 0);
      expect(res.vector, [1.0, 0.0]);
      expect(
          () => EmbeddingResult(
              modelId: 'm',
              modelVersion: '1',
              weightsSha256:
                  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
              frontendId: 'nemo-titanet-v1',
              vector: const [0.0, 0.0],
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              sampleCount: 1600),
          throwsArgumentError);
      expect(
          () => EmbeddingResult(
              modelId: 'm',
              modelVersion: '1',
              weightsSha256:
                  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
              frontendId: 'nemo-titanet-v1',
              vector: const [double.nan],
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              sampleCount: 1600),
          throwsArgumentError);
    });

    test('FakeVad detect propagates engine modelId to result', () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      final vad = FakeVad();
      final res = await vad.detect(
          chunk: chunk(16000),
          hopSamples: 512,
          lease: lease,
          token: SimpleCancellationToken());
      expect(res.modelId, vad.modelId);
    });

    test('VadEngineResult defensively copies and validates', () {
      final src = [0.0, 0.9, 0.4, 0.1, 0.0];
      final result = VadEngineResult(
          probabilities: src,
          hopSamples: 512,
          streamId: 's',
          formatRevision: 0,
          baseSamplePosition: 0,
          modelId: 'fake-vad');
      src[1] = 0.0; // mutating caller list must not affect result
      final kept = result.segments(minSpeechSamples: 512);
      expect(kept, hasLength(1));
      expect(kept.single.startSample, 512);
      expect(kept.single.endSample, 1536);
      expect(kept.single.confidence, closeTo((0.9 + 0.4) / 2, 1e-9));
      expect(
          () => VadEngineResult(
              probabilities: const [1.2],
              hopSamples: 512,
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              modelId: 'fake-vad'),
          throwsArgumentError);
      expect(
          () => VadEngineResult(
              probabilities: const [0.5],
              hopSamples: 0,
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              modelId: 'fake-vad'),
          throwsArgumentError);
    });

    test('low-confidence derivation and VAD both-cancelled case', () async {
      // Run mostly in the deadband below onset: mean confidence
      // falls under onsetThreshold -> isLowConfidence true.
      final result = VadEngineResult(
        probabilities: const [0.51, 0.36, 0.36, 0.36, 0.0],
        hopSamples: 512,
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 100000,
        modelId: 'fake-vad',
      );
      final segs = result.segments(minSpeechSamples: 512);
      expect(segs, hasLength(1));
      expect(segs.single.isLowConfidence, isTrue);
      expect(segs.single.confidence, lessThan(0.5));

      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      governor.cancelAllInferences();
      final token = SimpleCancellationToken()..cancel();
      await expectLater(
        FakeVad().detect(
            chunk: chunk(16000), hopSamples: 512, lease: lease, token: token),
        throwsA(isA<CancellationError>()),
      );
    });

    test('chunk rejects non-16k sample rates', () {
      expect(
          () => InferenceChunk(
              samples16k: Float32List(1600),
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              sampleRate: 48000),
          throwsArgumentError);
    });

    test('embedding attribution maps to original-clock SpeakerResult',
        () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      final c = InferenceChunk(
          samples16k: Float32List(16000),
          streamId: 'stream-9',
          formatRevision: 2,
          baseSamplePosition: 48000);
      final res = await FakeExtractor()
          .extract(chunk: c, lease: lease, token: SimpleCancellationToken());
      expect(res!.streamId, 'stream-9');
      expect(res.formatRevision, 2);
      expect(res.baseSamplePosition, 48000);
      expect(res.sampleCount, 16000);
      final sr = res.toSpeakerResult(
          speakerId: 'spk-1', confidence: 0.9, isOverlap: false);
      expect(sr.startPosition, 48000);
      expect(sr.endPosition, 64000);
      expect(sr.modelId,
          'fake-model@1#0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef/nemo-titanet-v1');
    });

    test('manifest runtime version pinning', () {
      final m = ModelManifest(
          id: 'titanet-small',
          version: '1',
          sha256Hex: _hex,
          sizeBytes: 10,
          licenseId: 'Apache-2.0',
          frontendId: 'nemo-titanet-v1',
          runtimeVersion: '1.24.1');
      m.verifyRuntimeVersion('1.24.1');
      expect(() => m.verifyRuntimeVersion('1.32.0'),
          throwsA(isA<ModelManifestError>()));
      expect(m.matchesDigest(_hex.toUpperCase()), isTrue);
      expect(m.matchesDigest('0' * 64), isFalse);
      // Unpinned manifest accepts any runtime.
      manifest().verifyRuntimeVersion('9.9.9');
    });

    test('requireCompatibleEmbeddings rejects any binding mismatch', () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      final res = (await FakeExtractor().extract(
          chunk: chunk(16000),
          lease: lease,
          token: SimpleCancellationToken()))!;
      requireCompatibleEmbeddings(res, res); // identical: ok
      EmbeddingResult variant({
        String modelId = 'fake-model',
        String modelVersion = '1',
        String? sha,
        String frontendId = 'nemo-titanet-v1',
        String streamId = 'stream-1',
      }) =>
          EmbeddingResult(
            modelId: modelId,
            modelVersion: modelVersion,
            weightsSha256: sha ??
                '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
            frontendId: frontendId,
            vector: const [1.0, 0.0],
            streamId: streamId,
            formatRevision: 1,
            baseSamplePosition: 0,
            sampleCount: 16000,
          );
      expect(() => requireCompatibleEmbeddings(res, variant(modelId: 'other')),
          throwsArgumentError);
      expect(() => requireCompatibleEmbeddings(res, variant(modelVersion: '2')),
          throwsArgumentError);
      expect(() => requireCompatibleEmbeddings(res, variant(sha: 'f' * 64)),
          throwsArgumentError);
      expect(
          () => requireCompatibleEmbeddings(
              res, variant(frontendId: 'other-frontend')),
          throwsArgumentError);
      expect(() => requireCompatibleEmbeddings(res, variant(streamId: 'x')),
          throwsArgumentError);
      final revMismatch = EmbeddingResult(
        modelId: 'fake-model',
        modelVersion: '1',
        weightsSha256:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        frontendId: 'nemo-titanet-v1',
        vector: const [1.0, 0.0],
        streamId: 'stream-1',
        formatRevision: 99,
        baseSamplePosition: 0,
        sampleCount: 16000,
      );
      expect(() => requireCompatibleEmbeddings(res, revMismatch),
          throwsArgumentError);
      final dimMismatch = EmbeddingResult(
        modelId: 'fake-model',
        modelVersion: '1',
        weightsSha256:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        frontendId: 'nemo-titanet-v1',
        vector: const [1.0, 0.0, 0.0],
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 0,
        sampleCount: 16000,
      );
      expect(() => requireCompatibleEmbeddings(res, dimMismatch),
          throwsArgumentError);
      expect(
          () => EmbeddingResult(
              modelId: '  ',
              modelVersion: '1',
              weightsSha256:
                  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
              frontendId: 'f',
              vector: const [1.0],
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              sampleCount: 1),
          throwsArgumentError);
    });

    test('segments restore through TimeMap (48k->16k, gap, mismatch)', () {
      VadSegment seg(int a, int b) => VadSegment(
          startSample: a,
          endSample: b,
          confidence: 0.9,
          isLowConfidence: false);
      final compacted = compactVadSegments(
        [seg(4800, 52800), seg(100800, 148800)],
        maxSilenceGapSamples: 24000,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      final map = compacted.toTimeMap(
        sourceStreamId: 'stream-1',
        sourceFormatRevision: 1,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      // Chunk at derived base 16000 (second run), hop 160 (10ms):
      // speech steps 0..99 => derived run [16000, 32000).
      final probs = List<double>.filled(100, 0.9);
      final result = VadEngineResult(
        probabilities: probs,
        hopSamples: 160,
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 16000,
        modelId: 'fake-vad',
      );
      final segs = result.segments(minSpeechSamples: 160, timeMap: map);
      expect(segs, hasLength(1));
      // Independent expectation: restore via entry floor rule only.
      expect(segs.single.startSample, 100800);
      expect(segs.single.endSample, 148800);
      // Naive base+offset would give 16000/32000: must differ.
      expect(segs.single.startSample, isNot(16000));
      // Attribution mismatch (wrong stream) is rejected.
      final wrong = VadEngineResult(
        probabilities: probs,
        hopSamples: 160,
        streamId: 'other-stream',
        formatRevision: 1,
        baseSamplePosition: 16000,
        modelId: 'fake-vad',
      );
      expect(() => wrong.segments(minSpeechSamples: 160, timeMap: map),
          throwsArgumentError);
    });

    test('segments restore through TimeMap (44.1k->16k)', () {
      VadSegment seg(int a, int b) => VadSegment(
          startSample: a,
          endSample: b,
          confidence: 0.9,
          isLowConfidence: false);
      final compacted = compactVadSegments(
        [seg(4410, 48510), seg(92610, 136710)],
        maxSilenceGapSamples: 10000,
        sourceSampleRate: 44100,
        derivedSampleRate: 16000,
      );
      final map = compacted.toTimeMap(
        sourceStreamId: 'stream-1',
        sourceFormatRevision: 1,
        sourceSampleRate: 44100,
        derivedSampleRate: 16000,
      );
      final result = VadEngineResult(
        probabilities: List<double>.filled(100, 0.9),
        hopSamples: 160,
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 16000,
        modelId: 'fake-vad',
      );
      final segs = result.segments(minSpeechSamples: 160, timeMap: map);
      expect(segs.single.startSample, 92610);
      expect(segs.single.endSample, 136710);
    });

    test('composite ids differing only after sha prefix never merge', () {
      EmbeddingResult emb(String sha) => EmbeddingResult(
            modelId: 'm',
            modelVersion: '1',
            weightsSha256: sha,
            frontendId: 'f',
            vector: const [1.0, 0.0],
            streamId: 's',
            formatRevision: 0,
            baseSamplePosition: 0,
            sampleCount: 1600,
          );
      final a = emb('01234567' + 'a' * 56);
      final b = emb('01234567' + 'b' * 56);
      expect(a.toSpeakerResult(speakerId: 'x', isOverlap: false).modelId,
          isNot(b.toSpeakerResult(speakerId: 'x', isOverlap: false).modelId));
      expect(() => requireCompatibleEmbeddings(a, b), throwsArgumentError);
    });

    test('gap-crossing run splits at entry boundaries (no silent span)', () {
      VadSegment seg(int a, int b) => VadSegment(
          startSample: a,
          endSample: b,
          confidence: 0.9,
          isLowConfidence: false);
      final compacted = compactVadSegments(
        [seg(4800, 52800), seg(100800, 148800)],
        maxSilenceGapSamples: 24000,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      final map = compacted.toTimeMap(
        sourceStreamId: 'stream-1',
        sourceFormatRevision: 1,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      // Derived run [15990, 16010) crosses the deleted-gap boundary
      // at derived 16000. hop=1 keeps positions exact.
      final probs = List<double>.filled(16010, 0.0);
      for (var i = 15990; i < 16010; i++) {
        probs[i] = 0.9;
      }
      final result = VadEngineResult(
        probabilities: probs,
        hopSamples: 1,
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 0,
        modelId: 'fake-vad',
      );
      final segs = result.segments(
          minSpeechSamples: 1, minSilenceSamples: 0, timeMap: map);
      expect(segs, hasLength(2));
      // Entry 1 slice [15990,16000): 4800 + 15990*3 .. 52800.
      expect(segs[0].startSample, 4800 + 15990 * 3);
      expect(segs[0].endSample, 52800);
      // Entry 2 slice [16000,16010): 100800 .. 100800+30.
      expect(segs[1].startSample, 100800);
      expect(segs[1].endSample, 100830);
      // Revision-only mismatch is rejected too.
      final wrongRev = VadEngineResult(
        probabilities: probs,
        hopSamples: 1,
        streamId: 'stream-1',
        formatRevision: 99,
        baseSamplePosition: 0,
        modelId: 'fake-vad',
      );
      expect(
          () => wrongRev.segments(
              minSpeechSamples: 1, minSilenceSamples: 0, timeMap: map),
          throwsArgumentError);
    });

    test('segments(timeMap:) rejects out-of-range runs (no clipping)', () {
      VadSegment seg(int a, int b) => VadSegment(
          startSample: a,
          endSample: b,
          confidence: 0.9,
          isLowConfidence: false);
      final compacted = compactVadSegments(
        [seg(4800, 52800), seg(100800, 148800)],
        maxSilenceGapSamples: 24000,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      final map = compacted.toTimeMap(
        sourceStreamId: 'stream-1',
        sourceFormatRevision: 1,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      // Chunk base beyond the mapped derived range (32000).
      final result = VadEngineResult(
        probabilities: List<double>.filled(10, 0.9),
        hopSamples: 160,
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 40000,
        modelId: 'fake-vad',
      );
      expect(() => result.segments(minSpeechSamples: 160, timeMap: map),
          throwsArgumentError);
    });

    test('segments(timeMap:) rejects partially out-of-range runs', () {
      VadSegment seg(int a, int b) => VadSegment(
          startSample: a,
          endSample: b,
          confidence: 0.9,
          isLowConfidence: false);
      final compacted = compactVadSegments(
        [seg(4800, 52800), seg(100800, 148800)],
        maxSilenceGapSamples: 24000,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      final map = compacted.toTimeMap(
        sourceStreamId: 'stream-1',
        sourceFormatRevision: 1,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      // Run starts inside the map but ends past its derived end.
      final overEnd = VadEngineResult(
        probabilities: List<double>.filled(200, 0.9),
        hopSamples: 160,
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 20000,
        modelId: 'fake-vad',
      );
      expect(() => overEnd.segments(minSpeechSamples: 160, timeMap: map),
          throwsArgumentError);
      // toSpeakerResultInSourceClock: attribution + range + revision.
      final emb = EmbeddingResult(
        modelId: 'fake-model',
        modelVersion: '1',
        weightsSha256:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        frontendId: 'nemo-titanet-v1',
        vector: const [1.0, 0.0],
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 16000,
        sampleCount: 16000,
      );
      final sr = emb.toSpeakerResultInSourceClock(map,
          speakerId: 'spk-1', confidence: 0.9, isOverlap: false);
      expect(sr.startPosition, 100800);
      expect(sr.endPosition, 148800);
      expect(
          () => emb.toSpeakerResultInSourceClock(map,
              speakerId: 'x', isOverlap: false, processingRevision: -1),
          throwsArgumentError);
    });

    test('VadEngine modelId propagates to result (getter assert)', () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      final vad = FakeVad();
      final res = await vad.detect(
          chunk: chunk(16000),
          hopSamples: 512,
          lease: lease,
          token: SimpleCancellationToken());
      expect(res.modelId, vad.modelId);
    });

    test('toSpeakerResultInSourceClock attribution/range/revision', () {
      VadSegment seg(int a, int b) => VadSegment(
          startSample: a,
          endSample: b,
          confidence: 0.9,
          isLowConfidence: false);
      final compacted = compactVadSegments(
        [seg(4800, 52800), seg(100800, 148800)],
        maxSilenceGapSamples: 24000,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      TimeMap mapFor(String stream, int rev) => compacted.toTimeMap(
            sourceStreamId: stream,
            sourceFormatRevision: rev,
            sourceSampleRate: 48000,
            derivedSampleRate: 16000,
          );
      EmbeddingResult emb({
        String streamId = 'stream-1',
        int base = 16000,
        int count = 16000,
      }) =>
          EmbeddingResult(
            modelId: 'fake-model',
            modelVersion: '1',
            weightsSha256:
                '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
            frontendId: 'nemo-titanet-v1',
            vector: const [1.0, 0.0],
            streamId: streamId,
            formatRevision: 1,
            baseSamplePosition: base,
            sampleCount: count,
          );
      final ok = emb().toSpeakerResultInSourceClock(mapFor('stream-1', 1),
          speakerId: 'spk-1', isOverlap: false);
      expect(ok.startPosition, 100800);
      expect(ok.endPosition, 148800);
      // Attribution mismatch (stream and revision independently).
      expect(
          () => emb(streamId: 'other').toSpeakerResultInSourceClock(
              mapFor('stream-1', 1),
              speakerId: 'x',
              isOverlap: false),
          throwsArgumentError);
      expect(
          () => emb().toSpeakerResultInSourceClock(mapFor('stream-1', 2),
              speakerId: 'x', isOverlap: false),
          throwsArgumentError);
      // Out-of-range embedding position is rejected by restore.
      expect(
          () => emb(base: 40000).toSpeakerResultInSourceClock(
              mapFor('stream-1', 1),
              speakerId: 'x',
              isOverlap: false),
          throwsA(isA<FormatMismatchError>()));
      // Negative revision is rejected before restore runs.
      expect(
          () => emb().toSpeakerResultInSourceClock(mapFor('stream-1', 1),
              speakerId: 'x', isOverlap: false, processingRevision: -1),
          throwsArgumentError);
    });

    test('44.1k interior floor offset via ML segments(timeMap:)', () {
      VadSegment seg(int a, int b) => VadSegment(
          startSample: a,
          endSample: b,
          confidence: 0.9,
          isLowConfidence: false);
      final compacted = compactVadSegments(
        [seg(4410, 48510), seg(92610, 136710)],
        maxSilenceGapSamples: 10000,
        sourceSampleRate: 44100,
        derivedSampleRate: 16000,
      );
      final map = compacted.toTimeMap(
        sourceStreamId: 'stream-1',
        sourceFormatRevision: 1,
        sourceSampleRate: 44100,
        derivedSampleRate: 16000,
      );
      // Derived run starting 1 sample into entry 2 (base 16001):
      // source = 92610 + (1*44100)~/16000 = 92610+2 = 92612.
      final result = VadEngineResult(
        probabilities: List<double>.filled(20, 0.9),
        hopSamples: 160,
        streamId: 'stream-1',
        formatRevision: 1,
        baseSamplePosition: 16001,
        modelId: 'fake-vad',
      );
      final segs = result.segments(minSpeechSamples: 160, timeMap: map);
      expect(segs.single.startSample, 92612);
    });

    test('chunk defensive copy blocks post-construction mutation', () {
      final src = Float32List.fromList([0.1, 0.2, 0.3]);
      final c = InferenceChunk(
          samples16k: src,
          streamId: 's',
          formatRevision: 0,
          baseSamplePosition: 0);
      src[0] = double.nan;
      expect(c.samples16k[0], closeTo(0.1, 1e-7));
      c.samples16k[0] = double.nan; // mutating the returned copy
      expect(c.samples16k[0], closeTo(0.1, 1e-7));
      expect(
          () => InferenceChunk(
              samples16k: Float32List(1),
              streamId: '   ',
              formatRevision: 0,
              baseSamplePosition: 0),
          throwsArgumentError);
    });

    test('InferenceChunk descriptor validation', () {
      expect(
          () => InferenceChunk(
              samples16k: Float32List(0),
              streamId: '',
              formatRevision: 0,
              baseSamplePosition: 0),
          throwsArgumentError);
      expect(
          () => InferenceChunk(
              samples16k: Float32List.fromList([double.nan]),
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0),
          throwsArgumentError);
    });

    // ML-02: sampleRate and normalizationMethod metadata
    test('ML-02: EmbeddingResult records sampleRate and normalizationMethod',
        () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      final res = await FakeExtractor().extract(
        chunk: chunk(16000),
        lease: lease,
        token: SimpleCancellationToken(),
      );
      // Default values from FakeExtractor (no explicit fields set)
      expect(res!.sampleRate, 16000);
      expect(res.normalizationMethod, isNull);

      // Explicit values
      final explicit = EmbeddingResult(
        modelId: 'm',
        modelVersion: '1',
        weightsSha256:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        frontendId: 'f',
        vector: const [1.0, 0.0],
        streamId: 's',
        formatRevision: 0,
        baseSamplePosition: 0,
        sampleCount: 1600,
        sampleRate: 16000,
        normalizationMethod: 'l2',
      );
      expect(explicit.sampleRate, 16000);
      expect(explicit.normalizationMethod, 'l2');
    });

    test('ML-02: non-16k sampleRate rejected', () {
      expect(
          () => EmbeddingResult(
              modelId: 'm',
              modelVersion: '1',
              weightsSha256:
                  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
              frontendId: 'f',
              vector: const [1.0],
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              sampleCount: 1,
              sampleRate: 48000),
          throwsArgumentError);
    });

    test('ML-02: blank normalizationMethod rejected', () {
      expect(
          () => EmbeddingResult(
              modelId: 'm',
              modelVersion: '1',
              weightsSha256:
                  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
              frontendId: 'f',
              vector: const [1.0],
              streamId: 's',
              formatRevision: 0,
              baseSamplePosition: 0,
              sampleCount: 1,
              normalizationMethod: '   '),
          throwsArgumentError);
    });

    test('ML-02: requireCompatibleEmbeddings rejects normalization mismatch',
        () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final lease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 1)!;
      final base = (await FakeExtractor().extract(
        chunk: chunk(16000),
        lease: lease,
        token: SimpleCancellationToken(),
      ))!;
      final l2Norm = EmbeddingResult(
        modelId: base.modelId,
        modelVersion: base.modelVersion,
        weightsSha256: base.weightsSha256,
        frontendId: base.frontendId,
        vector: base.vector,
        streamId: base.streamId,
        formatRevision: base.formatRevision,
        baseSamplePosition: base.baseSamplePosition,
        sampleCount: base.sampleCount,
        normalizationMethod: 'l2',
      );
      // base has null normalizationMethod, l2Norm has 'l2'
      expect(
          () => requireCompatibleEmbeddings(base, l2Norm), throwsArgumentError);
    });

    // RES-01: backpressure under queue saturation
    test('RES-01: ResourceGovernor rejects when budget exhausted', () {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      // Acquire nearly all budget
      final lease1 = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 140);
      expect(lease1, isNotNull);
      // Next acquisition should fail (budget ~150 bytes total)
      final lease2 = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 20);
      expect(lease2, isNull);
      // Recording-priority work should still be possible after
      // cancelling inferences
      governor.cancelAllInferences();
      expect(lease1!.isRevoked, isTrue);
      final recordingLease = governor.tryAcquire(
          priority: WorkPriority.recording, estimatedBytes: 100);
      expect(recordingLease, isNotNull);
    });

    test('RES-01: inference lease revocation enables recording priority',
        () async {
      final governor = ResourceGovernor(ResourceBudget.tier150());
      final infLease = governor.tryAcquire(
          priority: WorkPriority.inference, estimatedBytes: 100)!;
      expect(infLease.isRevoked, isFalse);

      // Simulate queue saturation: cancel all inferences
      governor.cancelAllInferences();
      expect(infLease.isRevoked, isTrue);

      // Recording should now succeed
      final recLease = governor.tryAcquire(
          priority: WorkPriority.recording, estimatedBytes: 100);
      expect(recLease, isNotNull);

      // Embedding with revoked lease returns null (skip ML)
      final emb = await FakeExtractor().extract(
        chunk: chunk(16000),
        lease: infLease,
        token: SimpleCancellationToken(),
      );
      expect(emb, isNull);
    });
  });
}
