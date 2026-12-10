/// Pipeline interface types (core-contracts.md Sections 8 and 9).
///
/// These are SDK-defined Dart types only. No third-party type is exposed.
/// All sample positions are source (original audio) sample frame indices
/// unless a field name says otherwise (`derived*` = derived-audio clock,
/// `source*` in [AlignedSegment] = original-audio clock).
///
/// Validation policy: factories throw [ArgumentError] on invalid values
/// in release builds too (asserts alone would be stripped). The only
/// deliberately non-validated range is [SpeakerResult.confidence],
/// whose range is [UNKNOWN] pending PoC calibration.
library;

// ---------------------------------------------------------------------------
// Section 8: SpeakerResult / ChunkPlan (UKN-05 frame definition)
// ---------------------------------------------------------------------------

/// Speaker identification result for one speech interval.
///
/// Session-scoped: [speakerId] is only meaningful within one session.
/// Embedding vectors from different [modelId] values must never be compared
/// directly (Section 8.1 contract).
class SpeakerResult {
  /// Session-scoped speaker identifier. `"UNKNOWN"` when undetermined.
  final String speakerId;

  /// Start sample frame index in the original-audio clock.
  final int startPosition;

  /// End sample frame index (exclusive) in the original-audio clock.
  final int endPosition;

  /// Confidence score, or null when unknown. Range is [UNKNOWN] (PoC);
  /// only finiteness is enforced.
  final double? confidence;

  /// Embedding model identifier (model name + version) that produced
  /// this result.
  final String modelId;

  /// Processing revision. Incremented when re-integrated.
  final int processingRevision;

  /// Whether this interval may contain overlapping speech.
  final bool isOverlap;

  /// Speaker identifier used when the speaker cannot be determined.
  static const String unknownSpeakerId = 'UNKNOWN';

  factory SpeakerResult({
    required String speakerId,
    required int startPosition,
    required int endPosition,
    double? confidence,
    required String modelId,
    required int processingRevision,
    required bool isOverlap,
  }) {
    if (speakerId.isEmpty) {
      throw ArgumentError.value(speakerId, 'speakerId', 'must not be empty');
    }
    if (modelId.isEmpty) {
      throw ArgumentError.value(modelId, 'modelId', 'must not be empty');
    }
    if (startPosition < 0 || startPosition >= endPosition) {
      throw ArgumentError('startPosition must be in [0, endPosition), '
          'got $startPosition >= $endPosition');
    }
    if (confidence != null && (confidence.isNaN || confidence.isInfinite)) {
      throw ArgumentError.value(confidence, 'confidence', 'must be finite');
    }
    if (processingRevision < 0) {
      throw ArgumentError.value(
          processingRevision, 'processingRevision', 'must be non-negative');
    }
    return SpeakerResult._internal(
      speakerId: speakerId,
      startPosition: startPosition,
      endPosition: endPosition,
      confidence: confidence,
      modelId: modelId,
      processingRevision: processingRevision,
      isOverlap: isOverlap,
    );
  }

  const SpeakerResult._internal({
    required this.speakerId,
    required this.startPosition,
    required this.endPosition,
    this.confidence,
    required this.modelId,
    required this.processingRevision,
    required this.isOverlap,
  });

  /// Whether the speaker is undetermined. UNKNOWN is a valid result,
  /// not an error; callers must not force-merge such results.
  bool get isUnknown => speakerId == unknownSpeakerId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SpeakerResult &&
          speakerId == other.speakerId &&
          startPosition == other.startPosition &&
          endPosition == other.endPosition &&
          confidence == other.confidence &&
          modelId == other.modelId &&
          processingRevision == other.processingRevision &&
          isOverlap == other.isOverlap;

  @override
  int get hashCode => Object.hash(speakerId, startPosition, endPosition,
      confidence, modelId, processingRevision, isOverlap);

  @override
  String toString() => 'SpeakerResult(speaker=$speakerId, '
      '[$startPosition, $endPosition), model=$modelId, '
      'rev=$processingRevision, overlap=$isOverlap)';
}

/// Plan for splitting a long recording into chunks.
///
/// The SDK returns the plan (and derived files/buffers); writing or
/// sending chunks is the host application's responsibility (Section 8.2).
class ChunkPlan {
  /// Start sample frame index in the original audio.
  final int sourceSpanStart;

  /// End sample frame index (exclusive) in the original audio.
  final int sourceSpanEnd;

  /// Padding samples added around the chunk (boundary-error guard).
  final int paddingSamples;

  /// Overlap samples shared with adjacent chunks.
  final int overlapSamples;

  /// Encoded format identifier (e.g. `"pcm16"`, `"opus"`), or null for
  /// uncompressed PCM. Value set is [UNKNOWN]; P0 assumes pcm16 WAV only.
  final String? encodedFormat;

  /// Digest of the chunk's input data, if computed.
  final String? inputDigest;

  /// Processing profile identifier, if any. Structure is [UNKNOWN].
  final String? processingProfile;

  factory ChunkPlan({
    required int sourceSpanStart,
    required int sourceSpanEnd,
    required int paddingSamples,
    required int overlapSamples,
    String? encodedFormat,
    String? inputDigest,
    String? processingProfile,
  }) {
    if (sourceSpanStart < 0 || sourceSpanStart >= sourceSpanEnd) {
      throw ArgumentError('sourceSpanStart must be in '
          '[0, sourceSpanEnd), got $sourceSpanStart >= $sourceSpanEnd');
    }
    if (paddingSamples < 0) {
      throw ArgumentError.value(
          paddingSamples, 'paddingSamples', 'must be non-negative');
    }
    if (overlapSamples < 0) {
      throw ArgumentError.value(
          overlapSamples, 'overlapSamples', 'must be non-negative');
    }
    return ChunkPlan._internal(
      sourceSpanStart: sourceSpanStart,
      sourceSpanEnd: sourceSpanEnd,
      paddingSamples: paddingSamples,
      overlapSamples: overlapSamples,
      encodedFormat: encodedFormat,
      inputDigest: inputDigest,
      processingProfile: processingProfile,
    );
  }

  const ChunkPlan._internal({
    required this.sourceSpanStart,
    required this.sourceSpanEnd,
    required this.paddingSamples,
    required this.overlapSamples,
    this.encodedFormat,
    this.inputDigest,
    this.processingProfile,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChunkPlan &&
          sourceSpanStart == other.sourceSpanStart &&
          sourceSpanEnd == other.sourceSpanEnd &&
          paddingSamples == other.paddingSamples &&
          overlapSamples == other.overlapSamples &&
          encodedFormat == other.encodedFormat &&
          inputDigest == other.inputDigest &&
          processingProfile == other.processingProfile;

  @override
  int get hashCode => Object.hash(
      sourceSpanStart,
      sourceSpanEnd,
      paddingSamples,
      overlapSamples,
      encodedFormat,
      inputDigest,
      processingProfile);

  @override
  String toString() => 'ChunkPlan(source=[$sourceSpanStart, $sourceSpanEnd), '
      'padding=$paddingSamples, overlap=$overlapSamples, '
      'encoded=$encodedFormat)';
}

// ---------------------------------------------------------------------------
// Section 9: Pipeline interface types
// ---------------------------------------------------------------------------

/// VAD speech interval in the original-audio clock (ML -> pipeline).
class VadSegment {
  /// Start sample frame index (original-audio clock).
  final int startSample;

  /// End sample frame index (exclusive, original-audio clock).
  final int endSample;

  /// VAD confidence score in [0.0, 1.0].
  final double confidence;

  /// True when below threshold but kept conservatively (OPT-01).
  /// Compaction must keep such intervals.
  final bool isLowConfidence;

  factory VadSegment({
    required int startSample,
    required int endSample,
    required double confidence,
    required bool isLowConfidence,
  }) {
    if (startSample < 0 || startSample >= endSample) {
      throw ArgumentError('startSample must be in [0, endSample), '
          'got $startSample >= $endSample');
    }
    if (confidence.isNaN || confidence < 0.0 || confidence > 1.0) {
      throw ArgumentError.value(
          confidence, 'confidence', 'must be in [0.0, 1.0]');
    }
    return VadSegment._internal(
      startSample: startSample,
      endSample: endSample,
      confidence: confidence,
      isLowConfidence: isLowConfidence,
    );
  }

  const VadSegment._internal({
    required this.startSample,
    required this.endSample,
    required this.confidence,
    required this.isLowConfidence,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VadSegment &&
          startSample == other.startSample &&
          endSample == other.endSample &&
          confidence == other.confidence &&
          isLowConfidence == other.isLowConfidence;

  @override
  int get hashCode =>
      Object.hash(startSample, endSample, confidence, isLowConfidence);

  @override
  String toString() => 'VadSegment([$startSample, $endSample), '
      'confidence=$confidence, lowConfidence=$isLowConfidence)';
}

/// Neutral external segment (e.g. ASR result) in the derived-audio clock.
///
/// [text] is byte-preserved: the SDK must never normalize or correct it
/// (ALIGN-02). [metadata] is a shallow defensive copy (the map itself is
/// unmodifiable; values are shared and must be treated as immutable).
/// No `==` is provided because Map-valued metadata has no canonical
/// equality here; compare fields explicitly if needed.
class ExternalSegment {
  /// Original text, preserved byte-for-byte.
  final String text;

  /// Start sample index in the derived-audio clock.
  final int derivedStart;

  /// End sample index (exclusive) in the derived-audio clock.
  final int derivedEnd;

  /// Provider-specific segment identifier, if any.
  final String? segmentId;

  /// Additional metadata (shallow-copied, unmodifiable map).
  /// Empty map is allowed.
  final Map<String, dynamic> metadata;

  factory ExternalSegment({
    required String text,
    required int derivedStart,
    required int derivedEnd,
    String? segmentId,
    Map<String, dynamic> metadata = const {},
  }) {
    if (derivedStart < 0 || derivedStart >= derivedEnd) {
      throw ArgumentError('derivedStart must be in [0, derivedEnd), '
          'got $derivedStart >= $derivedEnd');
    }
    return ExternalSegment._internal(
      text: text,
      derivedStart: derivedStart,
      derivedEnd: derivedEnd,
      segmentId: segmentId,
      metadata: Map<String, dynamic>.unmodifiable(metadata),
    );
  }

  const ExternalSegment._internal({
    required this.text,
    required this.derivedStart,
    required this.derivedEnd,
    this.segmentId,
    required this.metadata,
  });

  @override
  String toString() =>
      'ExternalSegment([$derivedStart, $derivedEnd), id=$segmentId)';
}

/// External segment restored to the original-audio clock via TimeMap
/// (ALIGN-01 output). [text] is byte-identical to the input text.
///
/// [metadata] is shallow-copied (see [ExternalSegment]); values must be
/// treated as immutable.
class AlignedSegment {
  /// Original text (byte-identical to [ExternalSegment.text]).
  final String text;

  /// Restored start sample frame index (original-audio clock).
  final int sourceStart;

  /// Restored end sample frame index (exclusive, original-audio clock).
  final int sourceEnd;

  /// Number of deleted gaps crossed during restoration. 0 means none.
  final int gapCrossed;

  /// True when restoration crossed a gap or is otherwise ambiguous.
  final bool isAmbiguous;

  /// Provider-specific segment identifier, preserved from the input.
  final String? segmentId;

  /// Metadata preserved from the input segment (shallow copy).
  final Map<String, dynamic> metadata;

  factory AlignedSegment({
    required String text,
    required int sourceStart,
    required int sourceEnd,
    required int gapCrossed,
    required bool isAmbiguous,
    String? segmentId,
    Map<String, dynamic> metadata = const {},
  }) {
    if (sourceStart < 0 || sourceStart >= sourceEnd) {
      throw ArgumentError('sourceStart must be in [0, sourceEnd), '
          'got $sourceStart >= $sourceEnd');
    }
    if (gapCrossed < 0) {
      throw ArgumentError.value(
          gapCrossed, 'gapCrossed', 'must be non-negative');
    }
    return AlignedSegment._internal(
      text: text,
      sourceStart: sourceStart,
      sourceEnd: sourceEnd,
      gapCrossed: gapCrossed,
      isAmbiguous: isAmbiguous,
      segmentId: segmentId,
      metadata: Map<String, dynamic>.unmodifiable(metadata),
    );
  }

  const AlignedSegment._internal({
    required this.text,
    required this.sourceStart,
    required this.sourceEnd,
    required this.gapCrossed,
    required this.isAmbiguous,
    this.segmentId,
    required this.metadata,
  });

  @override
  String toString() => 'AlignedSegment([$sourceStart, $sourceEnd), '
      'gapCrossed=$gapCrossed, ambiguous=$isAmbiguous, id=$segmentId)';
}

/// Overlapping pair of external segments (ALIGN-02 difference notice).
///
/// Overlap is not an error: both segments are preserved, the SDK does not
/// "resolve" the overlap, and the host application decides how to handle it.
///
/// Validity (enforced): [earlier] starts no later than [later],
/// `[overlapStart, overlapEnd)` equals the intersection of the two
/// derived ranges, and [type] matches that geometry
/// (`"full"` = identical ranges, `"nested"` = later inside earlier,
/// `"partial"` = crossing without containment).
class OverlapInfo {
  /// Segment starting earlier (or at the same position).
  final ExternalSegment earlier;

  /// Segment starting later.
  final ExternalSegment later;

  /// Start of the overlapping interval (derived sample index).
  final int overlapStart;

  /// End of the overlapping interval (exclusive, derived sample index).
  final int overlapEnd;

  /// Overlap kind: `"partial"`, `"full"`, or `"nested"`.
  final String type;

  factory OverlapInfo({
    required ExternalSegment earlier,
    required ExternalSegment later,
    required int overlapStart,
    required int overlapEnd,
    required String type,
  }) {
    if (earlier.derivedStart > later.derivedStart) {
      throw ArgumentError('earlier must start no later than later');
    }
    final expectedStart = later.derivedStart;
    final expectedEnd = earlier.derivedEnd < later.derivedEnd
        ? earlier.derivedEnd
        : later.derivedEnd;
    if (overlapStart != expectedStart || overlapEnd != expectedEnd) {
      throw ArgumentError('overlap range [$overlapStart, $overlapEnd) '
          'is not the intersection [$expectedStart, $expectedEnd) '
          'of the two segments');
    }
    final expectedType = (earlier.derivedStart == later.derivedStart &&
            earlier.derivedEnd == later.derivedEnd)
        ? 'full'
        : (later.derivedEnd <= earlier.derivedEnd ? 'nested' : 'partial');
    if (type != expectedType) {
      throw ArgumentError.value(
          type, 'type', 'geometry requires "$expectedType" for these ranges');
    }
    return OverlapInfo._internal(
      earlier: earlier,
      later: later,
      overlapStart: overlapStart,
      overlapEnd: overlapEnd,
      type: type,
    );
  }

  const OverlapInfo._internal({
    required this.earlier,
    required this.later,
    required this.overlapStart,
    required this.overlapEnd,
    required this.type,
  });

  @override
  String toString() => 'OverlapInfo(type=$type, '
      'overlap=[$overlapStart, $overlapEnd))';
}

/// Measurements produced by compaction/alignment processing (OPT-03).
class ProcessingMetrics {
  /// Wall-clock processing time.
  final Duration processingTime;

  /// Input size in bytes.
  final int inputBytes;

  /// Output size in bytes.
  final int outputBytes;

  /// Total duration of audio kept in the derived stream.
  final Duration keptDuration;

  /// Total duration removed (e.g. silence) from the derived stream.
  final Duration removedDuration;

  /// Number of buffer copies performed (Section 4.1).
  final int copyCount;

  // Non-const factory: Duration.isNegative is not a constant expression,
  // so the duration invariants cannot live in a const constructor assert.
  factory ProcessingMetrics({
    required Duration processingTime,
    required int inputBytes,
    required int outputBytes,
    required Duration keptDuration,
    required Duration removedDuration,
    required int copyCount,
  }) {
    void check(bool ok, String name) {
      if (!ok) {
        throw ArgumentError.value(name, name, 'must be non-negative');
      }
    }

    check(!processingTime.isNegative, 'processingTime');
    check(inputBytes >= 0, 'inputBytes');
    check(outputBytes >= 0, 'outputBytes');
    check(!keptDuration.isNegative, 'keptDuration');
    check(!removedDuration.isNegative, 'removedDuration');
    check(copyCount >= 0, 'copyCount');
    return ProcessingMetrics._internal(
      processingTime: processingTime,
      inputBytes: inputBytes,
      outputBytes: outputBytes,
      keptDuration: keptDuration,
      removedDuration: removedDuration,
      copyCount: copyCount,
    );
  }

  const ProcessingMetrics._internal({
    required this.processingTime,
    required this.inputBytes,
    required this.outputBytes,
    required this.keptDuration,
    required this.removedDuration,
    required this.copyCount,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ProcessingMetrics &&
          processingTime == other.processingTime &&
          inputBytes == other.inputBytes &&
          outputBytes == other.outputBytes &&
          keptDuration == other.keptDuration &&
          removedDuration == other.removedDuration &&
          copyCount == other.copyCount;

  @override
  int get hashCode => Object.hash(processingTime, inputBytes, outputBytes,
      keptDuration, removedDuration, copyCount);

  @override
  String toString() => 'ProcessingMetrics(time=$processingTime, '
      'in=$inputBytes, out=$outputBytes, kept=$keptDuration, '
      'removed=$removedDuration, copies=$copyCount)';
}
