/// SchneeAudio Core Contracts
///
/// This library defines the abstract types, interfaces, and records that
/// establish the data contracts for the entire SchneeAudio SDK.
///
/// All implementations must conform to these contracts. No implementation
/// logic is included here; only abstract definitions and immutable descriptors.
library;

import 'dart:typed_data';

// ---------------------------------------------------------------------------
// Sample Format
// ---------------------------------------------------------------------------

/// PCM sample encoding and bit depth.
enum SampleFormat {
  /// 16-bit signed integer, little-endian.
  pcmInt16,

  /// 24-bit signed integer, little-endian, packed in 3 bytes.
  pcmInt24,

  /// 32-bit IEEE 754 float, normalized to [-1.0, 1.0].
  pcmFloat32,
}

// ---------------------------------------------------------------------------
// Audio Format Descriptor
// ---------------------------------------------------------------------------

/// Immutable descriptor for an audio stream's format.
///
/// Any change to format parameters requires a new [AudioFormat] instance
/// with an incremented [formatRevision].
class AudioFormat {
  /// Sampling rate in Hz. Must be positive.
  final int sampleRate;

  /// Number of channels. P0 supports 1 (mono) and 2 (stereo).
  final int channelCount;

  /// Sample encoding format.
  final SampleFormat sampleFormat;

  /// Unique identifier for this stream within a session.
  final String streamId;

  /// Format revision number. Incremented on device change or interruption.
  final int formatRevision;

  factory AudioFormat({
    required int sampleRate,
    required int channelCount,
    required SampleFormat sampleFormat,
    required String streamId,
    required int formatRevision,
  }) {
    if (sampleRate <= 0) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'must be positive');
    }
    if (channelCount < 1) {
      throw ArgumentError.value(
          channelCount, 'channelCount', 'must be at least 1');
    }
    if (streamId.isEmpty) {
      throw ArgumentError.value(streamId, 'streamId', 'must not be empty');
    }
    if (formatRevision < 0) {
      throw ArgumentError.value(
          formatRevision, 'formatRevision', 'must be non-negative');
    }
    return AudioFormat._internal(
      sampleRate: sampleRate,
      channelCount: channelCount,
      sampleFormat: sampleFormat,
      streamId: streamId,
      formatRevision: formatRevision,
    );
  }

  const AudioFormat._internal({
    required this.sampleRate,
    required this.channelCount,
    required this.sampleFormat,
    required this.streamId,
    required this.formatRevision,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AudioFormat &&
          sampleRate == other.sampleRate &&
          channelCount == other.channelCount &&
          sampleFormat == other.sampleFormat &&
          streamId == other.streamId &&
          formatRevision == other.formatRevision;

  @override
  int get hashCode => Object.hash(
        sampleRate,
        channelCount,
        sampleFormat,
        streamId,
        formatRevision,
      );

  @override
  String toString() =>
      'AudioFormat($sampleRate Hz, $channelCount ch, $sampleFormat, '
      'stream=$streamId, rev=$formatRevision)';
}

// ---------------------------------------------------------------------------
// Audio Frame
// ---------------------------------------------------------------------------

/// Minimum transfer unit of PCM audio data.
///
/// The frame represents the half-open interval
/// `[startPosition, startPosition + sampleCount)`.
///
/// The constructor validates that [data.length] equals
/// `sampleCount * format.channelCount * bytesPerSample(format.sampleFormat)`.
/// A mismatch throws [FormatMismatchError] (see contract Section 10).
class AudioFrame {
  /// Format descriptor for this frame.
  final AudioFormat format;

  /// Start position in source sample frame index (int64).
  /// Must be non-negative.
  final int startPosition;

  /// Raw PCM buffer. Length must equal
  /// `sampleCount * format.channelCount * bytesPerSample(format.sampleFormat)`.
  final TypedData data;

  /// Number of sample frames in this frame.
  final int sampleCount;

  /// Whether this frame owns its buffer exclusively.
  /// If false, this is a borrowed view and must not outlive the callback scope.
  final bool isOwned;

  /// Creates an [AudioFrame] with mandatory length validation.
  ///
  /// Throws [FormatMismatchError] if [data.length] does not match
  /// `sampleCount * format.channelCount * bytesPerSample(format.sampleFormat)`.
  /// Throws [ArgumentError] if [startPosition] is negative.
  factory AudioFrame({
    required AudioFormat format,
    required int startPosition,
    required TypedData data,
    required int sampleCount,
    bool isOwned = true,
  }) {
    if (startPosition < 0) {
      throw ArgumentError.value(
          startPosition, 'startPosition', 'must be non-negative');
    }
    final expectedLength =
        sampleCount * format.channelCount * bytesPerSample(format.sampleFormat);
    if (data.lengthInBytes != expectedLength) {
      throw FormatMismatchError(
        message: 'AudioFrame data length mismatch: '
            'expected $expectedLength '
            '(sampleCount=$sampleCount * '
            'channelCount=${format.channelCount} * '
            'bytesPerSample=${bytesPerSample(format.sampleFormat)}), '
            'got ${data.lengthInBytes}',
        streamId: format.streamId,
        formatRevision: format.formatRevision,
      );
    }
    return AudioFrame._internal(
      format: format,
      startPosition: startPosition,
      data: data,
      sampleCount: sampleCount,
      isOwned: isOwned,
    );
  }

  const AudioFrame._internal({
    required this.format,
    required this.startPosition,
    required this.data,
    required this.sampleCount,
    this.isOwned = true,
  });

  /// End position (exclusive) in source sample frame index.
  int get endPosition => startPosition + sampleCount;

  /// Returns an owned copy of this frame's buffer.
  ///
  /// Ownership is cooperative (enforced by convention, not by type):
  /// only owned frames may cross Isolate boundaries (Section 4.1).
  /// Callers must use this before sending a borrowed view onward.
  AudioFrame toOwnedCopy() {
    if (isOwned) {
      return this;
    }
    final copy = Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    return AudioFrame(
      format: format,
      startPosition: startPosition,
      data: copy,
      sampleCount: sampleCount,
      isOwned: true,
    );
  }

  @override
  String toString() => 'AudioFrame([$startPosition, $endPosition), '
      '${format.sampleFormat}, owned=$isOwned)';
}

// ---------------------------------------------------------------------------
// TimeMap
// ---------------------------------------------------------------------------

/// A single piecewise mapping entry from derived audio to source audio.
///
/// [derivedStart]/[derivedEnd] are in the derived sample rate clock.
/// [sourceStart]/[sourceEnd]/[gapBefore] are in the source sample rate clock.
class TimeMapEntry {
  /// Start sample index in derived audio (derived sample rate).
  final int derivedStart;

  /// End sample index in derived audio (exclusive, derived sample rate).
  final int derivedEnd;

  /// Corresponding start sample index in source audio (source sample rate).
  final int sourceStart;

  /// Corresponding end sample index in source audio (exclusive, source sample rate).
  final int sourceEnd;

  /// Length of deleted gap before this entry (in source samples).
  /// Null if continuous with previous entry.
  final int? gapBefore;

  factory TimeMapEntry({
    required int derivedStart,
    required int derivedEnd,
    required int sourceStart,
    required int sourceEnd,
    int? gapBefore,
  }) {
    if (derivedStart < 0 || derivedStart >= derivedEnd) {
      throw ArgumentError('derivedStart must be in '
          '[0, derivedEnd), got $derivedStart >= $derivedEnd');
    }
    if (sourceStart < 0 || sourceStart >= sourceEnd) {
      throw ArgumentError('sourceStart must be in '
          '[0, sourceEnd), got $sourceStart >= $sourceEnd');
    }
    if (gapBefore != null && gapBefore < 0) {
      throw ArgumentError.value(
          gapBefore, 'gapBefore', 'must be non-negative when present');
    }
    return TimeMapEntry._internal(
      derivedStart: derivedStart,
      derivedEnd: derivedEnd,
      sourceStart: sourceStart,
      sourceEnd: sourceEnd,
      gapBefore: gapBefore,
    );
  }

  const TimeMapEntry._internal({
    required this.derivedStart,
    required this.derivedEnd,
    required this.sourceStart,
    required this.sourceEnd,
    this.gapBefore,
  });

  @override
  String toString() => 'TimeMapEntry(derived=[$derivedStart, $derivedEnd), '
      'source=[$sourceStart, $sourceEnd), gap=$gapBefore)';
}

/// Piecewise mapping from derived audio intervals to source audio intervals.
///
/// Used for time restoration after non-destructive editing, silence removal,
/// and resampling. Does NOT claim to restore deleted audio signals.
///
/// [entries] is immutable. The constructor performs a defensive copy and
/// the getter returns an unmodifiable view. To modify the mapping,
/// create a new [TimeMap] instance with an incremented [revision].
class TimeMap {
  /// Mapping entries sorted by [TimeMapEntry.derivedStart], non-overlapping.
  ///
  /// Returns the unmodifiable entry list (stored, not copied per call).
  /// External mutation is forbidden.
  List<TimeMapEntry> get entries => _entries;
  final List<TimeMapEntry> _entries;

  /// Source stream ID.
  final String sourceStreamId;

  /// Source format revision at the time of mapping creation.
  final int sourceFormatRevision;

  /// Source sample rate in Hz. Clock basis for [TimeMapEntry.sourceStart],
  /// [TimeMapEntry.sourceEnd], and [TimeMapEntry.gapBefore].
  final int sourceSampleRate;

  /// Derived sample rate in Hz. Clock basis for [TimeMapEntry.derivedStart]
  /// and [TimeMapEntry.derivedEnd]. Equal to [sourceSampleRate] when no
  /// resampling is applied.
  final int derivedSampleRate;

  /// Resampler delay correction in samples, expressed in the derived
  /// sample rate ([derivedSampleRate]). Zero if no delay.
  final int resamplerDelaySamples;

  /// Digest of input data (e.g., SHA-256 hex) for integrity verification.
  final String? inputDigest;

  /// Revision of this TimeMap itself. Incremented on reprocessing.
  final int revision;

  factory TimeMap({
    required List<TimeMapEntry> entries,
    required String sourceStreamId,
    required int sourceFormatRevision,
    required int sourceSampleRate,
    required int derivedSampleRate,
    int resamplerDelaySamples = 0,
    String? inputDigest,
    int revision = 1,
  }) {
    if (sourceSampleRate <= 0 || derivedSampleRate <= 0) {
      throw FormatMismatchError(
        message: 'TimeMap sample rates must be positive: '
            'sourceSampleRate=$sourceSampleRate, '
            'derivedSampleRate=$derivedSampleRate',
        streamId: sourceStreamId,
        formatRevision: sourceFormatRevision,
      );
    }
    // core-contracts.md Section 3.2.1: the delay is a non-negative integer
    // in derived-sample-rate units. A negative value is rejected with a
    // structured error at construction time (not an assert), so invalid
    // maps cannot propagate in release builds either.
    if (resamplerDelaySamples < 0) {
      throw FormatMismatchError(
        message: 'resamplerDelaySamples must be non-negative, '
            'got $resamplerDelaySamples',
        streamId: sourceStreamId,
        formatRevision: sourceFormatRevision,
      );
    }
    if (revision < 1) {
      throw FormatMismatchError(
        message: 'TimeMap revision must be at least 1, got $revision',
        streamId: sourceStreamId,
        formatRevision: sourceFormatRevision,
      );
    }
    // Section 3.1/3.2.1: entries form a contiguous derived stream
    // starting at 0, sorted by derivedStart, non-overlapping, with
    // source ranges in non-overlapping increasing order. gapBefore
    // must exactly record the deleted source gap before each entry
    // after the first (null for the first entry and for contiguous
    // entries) -- a mismatch would silently corrupt restoration.
    FormatMismatchError entryError(String message) => FormatMismatchError(
          message: message,
          streamId: sourceStreamId,
          formatRevision: sourceFormatRevision,
        );
    if (entries.isNotEmpty && entries.first.derivedStart != 0) {
      throw entryError('first TimeMap entry must start at derived 0, '
          'got ${entries.first.derivedStart}');
    }
    if (entries.isNotEmpty && entries.first.gapBefore != null) {
      throw entryError('first TimeMap entry must have gapBefore == null, '
          'got ${entries.first.gapBefore}');
    }
    for (var i = 1; i < entries.length; i++) {
      final prev = entries[i - 1];
      final cur = entries[i];
      if (cur.derivedStart != prev.derivedEnd) {
        throw entryError('TimeMap entries must be contiguous in the '
            'derived clock: entry $i starts at ${cur.derivedStart}, '
            'previous entry ends at ${prev.derivedEnd}');
      }
      if (cur.sourceStart < prev.sourceEnd) {
        throw entryError('TimeMap source ranges must not overlap or '
            'regress: entry $i starts at ${cur.sourceStart}, previous '
            'entry ends at ${prev.sourceEnd}');
      }
      final expectedGap = cur.sourceStart - prev.sourceEnd;
      if (expectedGap == 0 && cur.gapBefore != null) {
        throw entryError('entry $i is contiguous in the source clock '
            'but declares gapBefore=${cur.gapBefore}');
      }
      if (expectedGap > 0 && cur.gapBefore != expectedGap) {
        throw entryError('entry $i gapBefore=${cur.gapBefore} does not '
            'match the deleted source gap of $expectedGap samples');
      }
    }
    return TimeMap._internal(
      entries: List<TimeMapEntry>.unmodifiable(entries),
      sourceStreamId: sourceStreamId,
      sourceFormatRevision: sourceFormatRevision,
      sourceSampleRate: sourceSampleRate,
      derivedSampleRate: derivedSampleRate,
      resamplerDelaySamples: resamplerDelaySamples,
      inputDigest: inputDigest,
      revision: revision,
    );
  }

  TimeMap._internal({
    required List<TimeMapEntry> entries,
    required this.sourceStreamId,
    required this.sourceFormatRevision,
    required this.sourceSampleRate,
    required this.derivedSampleRate,
    this.resamplerDelaySamples = 0,
    this.inputDigest,
    this.revision = 1,
  })  : _entries = entries,
        assert(sourceSampleRate > 0, 'sourceSampleRate must be positive'),
        assert(derivedSampleRate > 0, 'derivedSampleRate must be positive'),
        assert(resamplerDelaySamples >= 0,
            'resamplerDelaySamples must be non-negative'),
        assert(revision >= 1, 'revision must be at least 1');

  @override
  String toString() =>
      'TimeMap(source=$sourceStreamId rev=$sourceFormatRevision, '
      'srcRate=$sourceSampleRate, derRate=$derivedSampleRate, '
      'entries=${_entries.length}, mapRev=$revision)';
}

// ---------------------------------------------------------------------------
// Error Types
// ---------------------------------------------------------------------------

/// Base class for all structured errors in SchneeAudio.
abstract class SchneeAudioError implements Exception {
  /// Machine-readable error code.
  String get code;

  /// Human-readable message.
  String get message;

  /// Associated stream ID, if applicable.
  String? get streamId;

  /// Associated format revision, if applicable.
  int? get formatRevision;

  @override
  String toString() => '$code: $message';
}

/// Format mismatch or unsupported format.
class FormatMismatchError extends SchneeAudioError {
  @override
  final String code = 'FORMAT_MISMATCH';
  @override
  final String message;
  @override
  final String? streamId;
  @override
  final int? formatRevision;

  FormatMismatchError({
    required this.message,
    this.streamId,
    this.formatRevision,
  });
}

/// Unsupported sample format or codec (core-contracts.md Section 2.1).
///
/// A specialization of [FormatMismatchError]: the format itself is not
/// rejected merely for mismatching the current stream, but because the SDK
/// does not support it at all (e.g. Int8, Float64, A-law, mu-law).
class UnsupportedFormatError extends FormatMismatchError {
  @override
  String get code => 'UNSUPPORTED_FORMAT';

  UnsupportedFormatError({
    required super.message,
    super.streamId,
    super.formatRevision,
  });
}

/// Data integrity violation (digest mismatch, corruption).
class DataIntegrityError extends SchneeAudioError {
  @override
  final String code = 'DATA_INTEGRITY';
  @override
  final String message;
  @override
  final String? streamId;
  @override
  final int? formatRevision;

  DataIntegrityError({
    required this.message,
    this.streamId,
    this.formatRevision,
  });
}

/// Bounded queue saturation or ring buffer overflow.
class BufferOverflowError extends SchneeAudioError {
  @override
  final String code = 'BUFFER_OVERFLOW';
  @override
  final String message;
  @override
  final String? streamId;
  @override
  final int? formatRevision;

  BufferOverflowError({
    required this.message,
    this.streamId,
    this.formatRevision,
  });
}

/// Explicit cancellation requested.
class CancellationError extends SchneeAudioError {
  @override
  final String code = 'CANCELLED';
  @override
  final String message;
  @override
  final String? streamId;
  @override
  final int? formatRevision;

  CancellationError({
    this.message = 'Operation was cancelled.',
    this.streamId,
    this.formatRevision,
  });
}

/// Resource exhaustion (OOM, storage full).
class ResourceExhaustedError extends SchneeAudioError {
  @override
  final String code = 'RESOURCE_EXHAUSTED';
  @override
  final String message;
  @override
  final String? streamId;
  @override
  final int? formatRevision;

  ResourceExhaustedError({
    required this.message,
    this.streamId,
    this.formatRevision,
  });
}

/// Pipeline processing failure wrapping a cause error.
class PipelineError extends SchneeAudioError {
  @override
  final String code = 'PIPELINE_ERROR';
  @override
  final String message;
  @override
  final String? streamId;
  @override
  final int? formatRevision;

  /// The underlying error that caused this pipeline failure.
  final SchneeAudioError cause;

  PipelineError({
    required this.message,
    required this.cause,
    this.streamId,
    this.formatRevision,
  });
}

/// ML model file not found at the specified path.
///
/// This is an SDK-defined structured error (not a third-party type).
/// When this error occurs, VAD/Embedding processing is skipped and
/// recording continues (ML-01 requirement).
class ModelNotPlacedError extends SchneeAudioError {
  @override
  final String code = 'MODEL_NOT_PLACED';
  @override
  final String message;
  @override
  final String? streamId;
  @override
  final int? formatRevision;

  /// File name of the missing model (directory path omitted for privacy).
  final String modelFileName;

  ModelNotPlacedError({
    required this.message,
    required this.modelFileName,
    this.streamId,
    this.formatRevision,
  });
}

/// ML model file digest does not match the expected value.
///
/// This is an SDK-defined structured error (not a third-party type).
/// Inherits from [DataIntegrityError] as it represents data corruption
/// or tampering. When this error occurs, inference is skipped and
/// recording continues (ML-01 requirement).
///
/// Digest values are truncated to prefix only in logs/messages
/// per NFR-08 (log confidentiality).
class ModelDigestMismatchError extends DataIntegrityError {
  @override
  String get code => 'MODEL_DIGEST_MISMATCH';

  /// First 8 hex characters of the expected digest.
  final String expectedDigestPrefix;

  /// First 8 hex characters of the actual digest.
  final String actualDigestPrefix;

  /// Model identifier (name + version) for diagnostics.
  final String modelIdentifier;

  ModelDigestMismatchError({
    required super.message,
    required this.expectedDigestPrefix,
    required this.actualDigestPrefix,
    required this.modelIdentifier,
    super.streamId,
    super.formatRevision,
  });
}

// ---------------------------------------------------------------------------
// Cancellation Token
// ---------------------------------------------------------------------------

/// Cooperative cancellation token for processing graphs.
///
/// Processors check [isCancelled] before each step. Cancellation does not
/// forcibly interrupt atomic operations; it prevents subsequent steps.
abstract class CancellationToken {
  /// Whether cancellation has been requested.
  bool get isCancelled;

  /// Throws [CancellationError] if cancelled.
  void throwIfCancelled();
}

// ---------------------------------------------------------------------------
// Audio Processor Interface
// ---------------------------------------------------------------------------

/// Single-input, single-output audio processing node.
///
/// Implementations must handle [flush], [reset], and [dispose] correctly.
/// The [process] method must NOT be called from strict realtime callbacks.
abstract class AudioProcessor {
  /// Required input format contract. Null accepts any format.
  AudioFormat? get requiredInputFormat;

  /// Output format contract. Null means same as input.
  AudioFormat? get outputFormat;

  /// Process a single audio frame.
  ///
  /// Must check [token] before starting work. Returns the processed frame.
  /// Throws [FormatMismatchError] if input format violates contract.
  /// Throws [CancellationError] if token is cancelled.
  Future<AudioFrame> process(AudioFrame input, CancellationToken token);

  /// Flush internal state. Used at stream boundaries.
  Future<void> flush();

  /// Reset internal state for reuse.
  Future<void> reset();

  /// Release resources. Instance is unusable after dispose.
  Future<void> dispose();
}

// ---------------------------------------------------------------------------
// Bounded Queue Contract
// ---------------------------------------------------------------------------

/// Drop policy when bounded queue is full.
enum DropPolicy {
  /// Reject new items with [BufferOverflowError].
  reject,

  /// Drop oldest item to make room.
  dropOldest,

  /// Drop newest item (the one being enqueued).
  dropNewest,
}

/// Contract for a capacity-bounded queue.
///
/// Unbounded queues are forbidden. Drop events must be notified.
abstract class BoundedQueue<T> {
  /// Maximum capacity.
  int get capacity;

  /// Current number of items.
  int get length;

  /// Whether the queue is full.
  bool get isFull;

  /// Dropped items (evicted oldest, rejected incoming, or items
  /// discarded at dispose), in drop order. Drops must never be silent:
  /// implementations emit here (and/or call a registered handler) for
  /// every drop, in addition to the return/exception signalling of
  /// [enqueue]. Items discarded by [dispose] are emitted here too.
  Stream<T> get droppedItems;

  /// Enqueue an item according to [dropPolicy].
  ///
  /// Returns true if the item was accepted, false if dropped (dropNewest).
  /// Throws [BufferOverflowError] if policy is [DropPolicy.reject] and full.
  /// Notifies listeners on any drop event.
  Future<bool> enqueue(T item);

  /// Dequeue an item. Returns null if empty.
  Future<T?> dequeue();

  /// Dispose the queue and release resources.
  Future<void> dispose();
}

// ---------------------------------------------------------------------------
// Utility: Bytes per sample
// ---------------------------------------------------------------------------

/// Returns bytes per sample for the given [SampleFormat].
int bytesPerSample(SampleFormat format) {
  switch (format) {
    case SampleFormat.pcmInt16:
      return 2;
    case SampleFormat.pcmInt24:
      return 3;
    case SampleFormat.pcmFloat32:
      return 4;
  }
}
