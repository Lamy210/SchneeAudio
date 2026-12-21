/// Inference worker contracts between the ML layer and the pipeline.
///
/// Implementations (native/ORT-backed) do not live in this package yet:
/// the contracts are fixed first so the pipeline can be tested against
/// fakes. Rules every implementation must follow:
/// - Never do network I/O or model downloads.
/// - Never run on a strict realtime callback thread; the caller
///   (worker isolate / platform layer) owns threading.
/// - Inputs are bounded views of core-owned buffers; implementations
///   must not retain them beyond the call.
/// - Every call carries the stream/format descriptor (streamId +
///   formatRevision + base position in the original-audio clock) so
///   results can never be silently attached to the wrong clock.
///
/// Cancellation semantics (fixed table):
/// | situation              | VadEngine          | EmbeddingExtractor |
/// |------------------------|--------------------|--------------------|
/// | token cancelled        | throw              | throw              |
/// | lease revoked          | throw              | return null        |
/// | both                   | throw (token wins) | throw (token wins) |
/// Token checks happen before lease checks. Mid-run revocation is
/// cooperative: implementations check between steps and then follow
/// the same row. A null embedding MUST map to UNKNOWN upstream,
/// never to a guessed identity.
library;

import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

/// Audio chunk descriptor pinning inputs to the original clock.
///
/// The sample buffer is defensively copied at construction: later
/// mutation of the caller's list cannot retroactively invalidate
/// the finite-value check (aliasing was a reviewed defect).
class InferenceChunk {
  final Float32List _samples;

  /// Samples are Float32 mono at [sampleRate] (16 kHz for this API;
  /// validated at construction so a wrong-rate buffer can never be
  /// silently interpreted as 16 kHz).
  ///
  /// Returns a fresh copy on every access: the internal buffer can
  /// never be mutated through this accessor, so the finite-value
  /// guarantee established at construction cannot be voided by
  /// aliasing. (Copies are O(n); inference inputs are segment-sized.)
  Float32List get samples16k => Float32List.fromList(_samples);

  /// Sample rate of [samples16k]; must be 16000 for this contract.
  final int sampleRate;

  /// Originating stream identity (see core stream contract).
  final String streamId;

  /// Format revision of [samples16k] on that stream.
  final int formatRevision;

  /// Absolute sample position of samples16k[0] in the samples'
  /// OWN clock (after any resampling/compaction, this is the
  /// derived clock — not necessarily the original clock).
  final int baseSamplePosition;

  InferenceChunk({
    required Float32List samples16k,
    required this.streamId,
    required this.formatRevision,
    required this.baseSamplePosition,
    this.sampleRate = 16000,
  }) : _samples = Float32List.fromList(samples16k) {
    if (sampleRate != 16000) {
      throw ArgumentError.value(
          sampleRate, 'sampleRate', 'this contract is 16 kHz mono only');
    }
    if (streamId.trim().isEmpty) {
      throw ArgumentError.value(streamId, 'streamId', 'must not be blank');
    }
    if (formatRevision < 0) {
      throw ArgumentError.value(
          formatRevision, 'formatRevision', 'must be >= 0');
    }
    if (baseSamplePosition < 0) {
      throw ArgumentError.value(
          baseSamplePosition, 'baseSamplePosition', 'must be >= 0');
    }
    for (final v in samples16k) {
      if (v.isNaN || v.isInfinite) {
        throw ArgumentError.value(
            v, 'samples16k', 'must contain only finite values');
      }
    }
  }
}

/// Offline voice-activity detection over a 16 kHz mono chunk.
abstract interface class VadEngine {
  /// Model identity this engine is bound to (mirrors
  /// EmbeddingExtractor.modelId; results carry it in
  /// VadEngineResult.modelId and implementations must not mislabel).
  String get modelId;

  /// Returns per-step speech probabilities for [chunk].
  /// See the library doc for cancellation semantics.
  Future<VadEngineResult> detect({
    required InferenceChunk chunk,
    required int hopSamples,
    required GovernorLease lease,
    required CancellationToken token,
  });
}

/// Result of one VAD pass, attributed to its source chunk.
///
/// Attribution is mandatory: [streamId]/[formatRevision] must echo
/// the chunk the probabilities were computed from, and
/// [baseSamplePosition] is that chunk's offset in its OWN clock.
/// [segments] with a TimeMap restores to the original clock, so
/// results from different streams/revisions can never be silently
/// merged downstream.
class VadEngineResult {
  /// Per-step speech probabilities in [0, 1] (defensive copy,
  /// unmodifiable).
  final List<double> probabilities;

  /// Step size in samples the probabilities correspond to.
  final int hopSamples;

  final String streamId;
  final int formatRevision;
  final int baseSamplePosition;

  /// Engine/model identity that produced these probabilities
  /// (attribution: results must never be silently re-labeled).
  final String modelId;

  VadEngineResult({
    required List<double> probabilities,
    required this.hopSamples,
    required this.streamId,
    required this.formatRevision,
    required this.baseSamplePosition,
    required this.modelId,
  }) : probabilities = List<double>.unmodifiable(_validated(probabilities)) {
    if (modelId.trim().isEmpty) {
      throw ArgumentError.value(modelId, 'modelId', 'must not be blank');
    }
    if (hopSamples <= 0) {
      throw ArgumentError.value(hopSamples, 'hopSamples', 'must be > 0');
    }
    if (streamId.trim().isEmpty) {
      throw ArgumentError.value(streamId, 'streamId', 'must not be blank');
    }
    if (formatRevision < 0) {
      throw ArgumentError.value(
          formatRevision, 'formatRevision', 'must be >= 0');
    }
    if (baseSamplePosition < 0) {
      throw ArgumentError.value(
          baseSamplePosition, 'baseSamplePosition', 'must be >= 0');
    }
  }

  static List<double> _validated(List<double> probs) {
    final out = List<double>.filled(probs.length, 0.0);
    for (var i = 0; i < probs.length; i++) {
      final v = probs[i];
      if (v.isNaN || v.isInfinite || v < 0 || v > 1) {
        throw ArgumentError.value(
            v, 'probabilities', 'must be finite values in [0, 1]');
      }
      out[i] = v;
    }
    return out;
  }

  /// Speech runs via the core hysteresis rule. Confidence is the
  /// mean probability inside each run (not a fixed constant).
  /// isLowConfidence follows the core contract: a run whose mean
  /// confidence falls below [onsetThreshold] (possible when most
  /// of the run sits in the hysteresis deadband below onset) is
  /// flagged low-confidence and must be kept conservatively by
  /// compaction.
  ///
  /// Clock semantics (the former simple-addition behavior was a
  /// defect): [baseSamplePosition] is the chunk start in the
  /// CHUNK's own clock. When [timeMap] is provided, every run is
  /// restored through it (derived -> original clock, honoring rate
  /// conversion, deleted gaps and holes piecewise) and the map's
  /// stream/revision must match this result's attribution or an
  /// [ArgumentError] is thrown. When omitted, the chunk clock is
  /// ASSUMED to already be the original clock (same rate, no
  /// compaction before VAD) and positions are base+offset — only
  /// valid under that assumption; pipelines that resample or
  /// compact before VAD MUST pass the TimeMap.
  List<VadSegment> segments({
    double onsetThreshold = 0.5,
    double offsetThreshold = 0.35,
    int minSpeechSamples = 4000,
    int minSilenceSamples = 1600,
    TimeMap? timeMap,
  }) {
    if (timeMap != null &&
        (timeMap.sourceStreamId != streamId ||
            timeMap.sourceFormatRevision != formatRevision)) {
      throw ArgumentError('TimeMap attribution mismatch: map='
          '${timeMap.sourceStreamId}@${timeMap.sourceFormatRevision} '
          'result=$streamId@$formatRevision');
    }
    final runs = hysteresisSpeechRuns(
      probabilities,
      samplesPerStep: hopSamples,
      onsetThreshold: onsetThreshold,
      offsetThreshold: offsetThreshold,
      minSpeechSamples: minSpeechSamples,
      minSilenceSamples: minSilenceSamples,
    );
    final out = <VadSegment>[];
    for (final r in runs) {
      out.addAll(_segmentsForRun(r.start, r.end, onsetThreshold, timeMap));
    }
    return List<VadSegment>.unmodifiable(out);
  }

  /// Segments for one chunk-relative run. With a TimeMap, runs are
  /// split at entry boundaries so a run crossing a deleted gap or
  /// hole yields one segment per entry (never a single segment
  /// silently spanning missing audio); the discarded gap remains
  /// visible as the jump between consecutive segment ranges.
  List<VadSegment> _segmentsForRun(
      int start, int end, double onsetThreshold, TimeMap? timeMap) {
    if (timeMap == null) {
      // Same-clock assumption (documented on segments()).
      final confidence = _meanProb(start, end);
      return [
        VadSegment(
          startSample: start + baseSamplePosition,
          endSample: end + baseSamplePosition,
          confidence: confidence,
          isLowConfidence: confidence < onsetThreshold,
        ),
      ];
    }
    final derivedStart = baseSamplePosition + start;
    final derivedEnd = baseSamplePosition + end;
    // Strict range: runs outside the mapped derived range are
    // rejected, never silently clipped (clipping would fabricate
    // positions at map edges). Mirrors restoreDerivedRange.
    final entries = timeMap.entries;
    if (entries.isEmpty ||
        derivedStart < entries.first.derivedStart ||
        derivedEnd > entries.last.derivedEnd) {
      throw ArgumentError('derived run [$derivedStart, $derivedEnd) '
          'outside TimeMap range '
          '[${entries.isEmpty ? 0 : entries.first.derivedStart}, '
          '${entries.isEmpty ? 0 : entries.last.derivedEnd})');
    }
    final out = <VadSegment>[];
    var cursor = derivedStart;
    for (final entry in timeMap.entries) {
      if (entry.derivedEnd <= cursor) continue;
      if (entry.derivedStart >= derivedEnd) break;
      final sliceStart =
          cursor < entry.derivedStart ? entry.derivedStart : cursor;
      final sliceEnd =
          entry.derivedEnd < derivedEnd ? entry.derivedEnd : derivedEnd;
      if (sliceEnd <= sliceStart) continue;
      final confidence = _meanProb(
          sliceStart - baseSamplePosition, sliceEnd - baseSamplePosition);
      final restored = restoreDerivedRange(timeMap, sliceStart, sliceEnd);
      out.add(VadSegment(
        startSample: restored.sourceStart,
        endSample: restored.sourceEnd,
        confidence: confidence,
        isLowConfidence: confidence < onsetThreshold,
      ));
      cursor = sliceEnd;
    }
    if (out.isEmpty) {
      throw ArgumentError('derived run [$derivedStart, $derivedEnd) has '
          'no overlap with the TimeMap entries');
    }
    return out;
  }

  double _meanProb(int startSample, int endSample) {
    final a = startSample ~/ hopSamples;
    final b = endSample ~/ hopSamples;
    if (b <= a) return 0.0;
    var sum = 0.0;
    for (var i = a; i < b && i < probabilities.length; i++) {
      sum += probabilities[i];
    }
    return sum / (b - a);
  }
}

/// Composite model identity key: (modelId, modelVersion,
/// weightsSha256, frontendId). Embeddings are only comparable
/// when their keys are equal; [toString] is the canonical form
/// used as the core SpeakerResult.modelId so downstream merging
/// cannot conflate different bindings.
class ModelIdentityKey {
  final String modelId;
  final String modelVersion;
  final String weightsSha256;
  final String frontendId;

  const ModelIdentityKey({
    required this.modelId,
    required this.modelVersion,
    required this.weightsSha256,
    required this.frontendId,
  });

  @override
  bool operator ==(Object other) =>
      other is ModelIdentityKey &&
      other.modelId == modelId &&
      other.modelVersion == modelVersion &&
      other.weightsSha256 == weightsSha256 &&
      other.frontendId == frontendId;

  @override
  int get hashCode =>
      Object.hash(modelId, modelVersion, weightsSha256, frontendId);

  @override
  String toString() => '$modelId@$modelVersion#$weightsSha256/$frontendId';
}

/// One embedding result, carrying its model identity and the
/// attribution of the chunk it was computed from.
class EmbeddingResult {
  /// Model that produced [vector] (must match the manifest id used
  /// at integration time; cross-model vectors are never compared).
  final String modelId;

  /// Packaging version of the producing model (see ModelManifest).
  final String modelVersion;

  /// Weights SHA-256 (64 lowercase hex) of the producing model.
  final String weightsSha256;

  /// Frontend identifier (e.g. 'nemo-titanet-v1'): embeddings from
  /// different frontends are not comparable even for the same model.
  final String frontendId;

  /// Embedding vector (defensive copy, unmodifiable, finite, non-zero).
  final List<double> vector;

  /// Source attribution echoed from the input chunk; integration
  /// must reject results whose attribution does not match the
  /// chunk/segments they are attached to.
  final String streamId;
  final int formatRevision;
  final int baseSamplePosition;

  /// Number of source samples the embedding was computed from
  /// (segment length in the original clock).
  final int sampleCount;

  /// Sample rate of the audio the embedding was computed from.
  /// ML-02 compliance: always 16000 for this contract (validated
  /// at InferenceChunk construction), recorded here so downstream
  /// consumers can verify without re-deriving from the chunk.
  final int sampleRate;

  /// Normalization method applied to the embedding vector before
  /// output (e.g. 'l2', 'none', 'mean-subtract'). ML-02 compliance:
  /// embeddings from different normalization methods are not
  /// comparable; this field enables mechanical rejection.
  /// Null when normalization is unknown or not applicable.
  final String? normalizationMethod;

  EmbeddingResult({
    required this.modelId,
    required this.modelVersion,
    required this.weightsSha256,
    required this.frontendId,
    required List<double> vector,
    required this.streamId,
    required this.formatRevision,
    required this.baseSamplePosition,
    required this.sampleCount,
    this.sampleRate = 16000,
    this.normalizationMethod,
  }) : vector = List<double>.unmodifiable(_validated(modelId, vector)) {
    if (modelVersion.trim().isEmpty) {
      throw ArgumentError.value(
          modelVersion, 'modelVersion', 'must not be blank');
    }
    if (frontendId.trim().isEmpty) {
      throw ArgumentError.value(frontendId, 'frontendId', 'must not be blank');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(weightsSha256)) {
      throw ArgumentError.value(weightsSha256, 'weightsSha256',
          'must be 64 lowercase hex characters');
    }
    if (sampleCount <= 0) {
      throw ArgumentError.value(sampleCount, 'sampleCount', 'must be > 0');
    }
    if (streamId.trim().isEmpty) {
      throw ArgumentError.value(streamId, 'streamId', 'must not be blank');
    }
    if (formatRevision < 0 || baseSamplePosition < 0) {
      throw ArgumentError('formatRevision/baseSamplePosition must be >= 0');
    }
    if (sampleRate != 16000) {
      throw ArgumentError.value(
          sampleRate, 'sampleRate', 'this contract is 16 kHz mono only');
    }
    if (normalizationMethod != null && normalizationMethod!.trim().isEmpty) {
      throw ArgumentError.value(normalizationMethod, 'normalizationMethod',
          'must not be blank when specified');
    }
  }

  static List<double> _validated(String modelId, List<double> v) {
    if (modelId.trim().isEmpty) {
      throw ArgumentError.value(modelId, 'modelId', 'must not be blank');
    }
    if (v.isEmpty) {
      throw ArgumentError.value(v, 'vector', 'must not be empty');
    }
    var anyNonZero = false;
    for (final x in v) {
      if (x.isNaN || x.isInfinite) {
        throw ArgumentError.value(x, 'vector', 'must be finite');
      }
      // Existence-based zero check: norm-squared would overflow to
      // Infinity for huge values and underflow to 0 for tiny ones.
      if (x != 0.0) anyNonZero = true;
    }
    if (!anyNonZero) {
      throw ArgumentError.value(v, 'vector', 'must be non-zero');
    }
    return v;
  }

  /// Maps this embedding onto a core SpeakerResult in the original
  /// clock: [baseSamplePosition, baseSamplePosition + sampleCount).
  ///
  /// Binding preservation: core compares SpeakerResult.modelId
  /// strings only, so the result's modelId is the COMPOSITE
  /// `modelId@modelVersion#<full weightsSha256>/frontendId`.
  /// Two embeddings differing in any binding component — including
  /// digests that merely share an 8-hex-digit prefix — therefore
  /// produce different core modelIds and can never be merged
  /// downstream; the binding cannot be lost at this boundary.
  /// Callers must still verify streamId/formatRevision against the
  /// target session before attaching (this helper only positions;
  /// it does not mint or merge identities).
  SpeakerResult toSpeakerResult({
    required String speakerId,
    double? confidence,
    required bool isOverlap,
    int processingRevision = 0,
  }) {
    if (processingRevision < 0) {
      throw ArgumentError.value(
          processingRevision, 'processingRevision', 'must be >= 0');
    }
    return SpeakerResult(
      speakerId: speakerId,
      startPosition: baseSamplePosition,
      endPosition: baseSamplePosition + sampleCount,
      confidence: confidence,
      modelId: identityKey.toString(),
      processingRevision: processingRevision,
      isOverlap: isOverlap,
    );
  }

  /// Composite identity key of this embedding's producing model.
  ModelIdentityKey get identityKey => ModelIdentityKey(
        modelId: modelId,
        modelVersion: modelVersion,
        weightsSha256: weightsSha256,
        frontendId: frontendId,
      );

  /// Converts to a SpeakerResult in the ORIGINAL clock through
  /// [timeMap] (derived [baseSamplePosition] -> source range).
  /// Attribution (stream/revision) must match the map. The mapped
  /// range may span deleted gaps/holes; callers needing per-entry
  /// precision should restore sub-ranges themselves.
  SpeakerResult toSpeakerResultInSourceClock(
    TimeMap timeMap, {
    required String speakerId,
    double? confidence,
    required bool isOverlap,
    int processingRevision = 0,
  }) {
    if (timeMap.sourceStreamId != streamId ||
        timeMap.sourceFormatRevision != formatRevision) {
      throw ArgumentError('TimeMap attribution mismatch: map='
          '${timeMap.sourceStreamId}@${timeMap.sourceFormatRevision} '
          'result=$streamId@$formatRevision');
    }
    if (processingRevision < 0) {
      throw ArgumentError.value(
          processingRevision, 'processingRevision', 'must be >= 0');
    }
    final restored = restoreDerivedRange(
        timeMap, baseSamplePosition, baseSamplePosition + sampleCount);
    return SpeakerResult(
      speakerId: speakerId,
      startPosition: restored.sourceStart,
      endPosition: restored.sourceEnd,
      confidence: confidence,
      modelId: identityKey.toString(),
      processingRevision: processingRevision,
      isOverlap: isOverlap,
    );
  }
}

/// Speaker embedding extraction over one speech chunk.
abstract interface class EmbeddingExtractor {
  /// Model identity this extractor is bound to.
  String get modelId;

  /// Returns the embedding, or null when inference is degraded
  /// (revoked lease, too-short input). See the library doc for the
  /// cancellation table (token cancellation throws instead).
  ///
  /// Obligation: the returned result's modelId MUST equal this
  /// extractor's [modelId]. Downstream integration trusts
  /// result.modelId alone (core SpeakerEmbedding), so a mislabeled
  /// result would silently compare cross-model vectors; returning
  /// a result whose modelId differs is a contract violation.
  Future<EmbeddingResult?> extract({
    required InferenceChunk chunk,
    required GovernorLease lease,
    required CancellationToken token,
  });
}

/// Rejects embedding pairs that must never be compared: different
/// modelId, modelVersion, weights digest, frontend id, sample rate,
/// or normalization method. Cosine comparison across any of these
/// boundaries is meaningless even when dimensions happen to match,
/// so integration code must call this before comparing/restoring
/// embeddings from two sources.
void requireCompatibleEmbeddings(EmbeddingResult a, EmbeddingResult b) {
  String? mismatch(String field, Object? x, Object? y) =>
      x == y ? null : '$field differs ($x vs $y)';
  final problem = mismatch('modelId', a.modelId, b.modelId) ??
      mismatch('modelVersion', a.modelVersion, b.modelVersion) ??
      mismatch('weightsSha256', a.weightsSha256, b.weightsSha256) ??
      mismatch('frontendId', a.frontendId, b.frontendId) ??
      mismatch('sampleRate', a.sampleRate, b.sampleRate) ??
      mismatch('normalizationMethod', a.normalizationMethod,
          b.normalizationMethod) ??
      mismatch('dimension', a.vector.length, b.vector.length);
  if (problem != null) {
    throw ArgumentError('incompatible embeddings: $problem');
  }
  if (a.streamId != b.streamId || a.formatRevision != b.formatRevision) {
    throw ArgumentError('incompatible embeddings: stream attribution '
        'differs (${a.streamId}@${a.formatRevision} vs '
        '${b.streamId}@${b.formatRevision})');
  }
}
