/// VAD worker: isolate-based voice activity detection using an approved
/// inference runtime.
///
/// This file provides the worker scaffold that integrates with the core
/// pipeline via [VadEngine]. The actual ONNX Runtime FFI bindings are
/// supplied by a platform-specific implementation; this module handles:
/// - Model loading via [verifyModelFile] (ML-01: missing/digest/OOM → skip)
/// - Cancellation token and governor lease enforcement
/// - Graceful degradation: inference failures never stop recording
///
/// Architecture (per local-ml-pipeline.md §5):
/// ```
/// [Recording Isolate] → [BoundedQueue] → [ML Worker Isolate (this)]
/// ```
/// The recording isolate never runs inference. This worker consumes
/// owned buffer copies from the queue and produces [VadEngineResult]s.
library;

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'inference_worker.dart';
import 'model_store.dart';

/// Configuration for the VAD worker isolate.
///
/// All fields are immutable descriptors safe to pass via SendPort.
class VadWorkerConfig {
  /// Verified model to load. Obtained from [verifyModelFile].
  final VerifiedModel model;

  /// Hop size in samples for VAD probability output.
  /// Silero VAD v5.1 at 16 kHz uses 512 samples (32 ms).
  final int hopSamples;

  /// Minimum speech segment length in samples. Shorter runs are discarded.
  final int minSpeechSamples;

  /// Minimum silence gap in samples before splitting segments.
  final int minSilenceSamples;

  /// Onset threshold for hysteresis speech run detection.
  final double onsetThreshold;

  /// Offset threshold for hysteresis speech run detection.
  final double offsetThreshold;

  const VadWorkerConfig({
    required this.model,
    this.hopSamples = 512,
    this.minSpeechSamples = 4000,
    this.minSilenceSamples = 1600,
    this.onsetThreshold = 0.5,
    this.offsetThreshold = 0.35,
  });
}

/// Abstract factory for creating platform-specific VAD inference backends.
///
/// Implementations wrap the native ONNX Runtime session and expose it
/// through the [VadEngine] contract. This indirection keeps the public
/// API free of third-party types (CLAUDE.md rule).
abstract interface class VadBackendFactory {
  /// Creates a [VadEngine] backed by the verified model.
  ///
  /// Returns null if the backend cannot be initialized (e.g., native
  /// library missing, incompatible runtime version). The worker treats
  /// null as "ML unavailable" and skips VAD per ML-01.
  Future<VadEngine?> create(VerifiedModel model);

  /// Disposes all native resources held by this factory.
  Future<void> dispose();
}

/// VAD worker that wraps a [VadBackendFactory] and enforces ML-01
/// graceful degradation.
///
/// Usage:
/// ```dart
/// final worker = VadWorker(factory: myOrtFactory, config: config);
/// await worker.initialize(); // loads model; sets _available
/// // In pipeline loop:
/// final result = await worker.detect(chunk, lease, token);
/// // result is null when ML is unavailable or degraded
/// ```
class VadWorker {
  final VadBackendFactory _factory;
  final VadWorkerConfig config;

  VadEngine? _engine;
  bool _initialized = false;
  bool _available = false;

  /// Diagnostic: why ML is unavailable (null when available).
  String? unavailabilityReason;

  VadWorker({
    required VadBackendFactory factory,
    required this.config,
  }) : _factory = factory;

  /// Whether the VAD backend is loaded and ready.
  bool get isAvailable => _available;

  /// Initializes the worker: loads the model via the backend factory.
  ///
  /// On any failure (model load, native init, OOM), sets [_available]
  /// to false and records the reason. Does NOT throw — the pipeline
  /// continues without VAD per ML-01.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    try {
      _engine = await _factory.create(config.model);
      _available = _engine != null;
      if (!_available) {
        unavailabilityReason =
            'VadBackendFactory.create returned null for '
            '${config.model.manifest.id}';
      }
    } on ModelNotPlacedError catch (e) {
      _available = false;
      unavailabilityReason = 'Model not placed: ${e.message}';
    } on ModelDigestMismatchError catch (e) {
      _available = false;
      unavailabilityReason = 'Model digest mismatch: ${e.message}';
    } on ResourceExhaustedError catch (e) {
      _available = false;
      unavailabilityReason = 'Resource exhausted: ${e.message}';
    } on PipelineError catch (e) {
      _available = false;
      unavailabilityReason = 'Pipeline error: ${e.message}';
    } catch (e) {
      _available = false;
      unavailabilityReason = 'Unexpected error: $e';
    }
  }

  /// Runs VAD on [chunk], respecting cancellation and lease revocation.
  ///
  /// Returns null when:
  /// - Backend is not available ([initialize] failed)
  /// - Lease is revoked (embedding-style graceful return)
  /// - Token is cancelled (throws [CancellationError] per contract)
  /// - Inference fails internally (logged, returns null)
  ///
  /// Per the cancellation table in inference_worker.dart:
  /// | situation       | VadEngine behavior |
  /// |-----------------|--------------------|
  /// | token cancelled | throw              |
  /// | lease revoked   | throw              |
  /// | both            | throw (token wins) |
  Future<VadEngineResult?> detect({
    required InferenceChunk chunk,
    required GovernorLease lease,
    required CancellationToken token,
  }) async {
    token.throwIfCancelled();

    if (!_available || _engine == null) {
      return null;
    }

    if (lease.isRevoked) {
      throw CancellationError(
        message: 'Governor lease revoked during VAD',
        streamId: chunk.streamId,
        formatRevision: chunk.formatRevision,
      );
    }

    try {
      return await _engine!.detect(
        chunk: chunk,
        hopSamples: config.hopSamples,
        lease: lease,
        token: token,
      );
    } on CancellationError {
      rethrow;
    } catch (e) {
      // ML-01: inference failure → skip ML, recording continues.
      // Log the error (caller should attach a diagnostic listener).
      unavailabilityReason = 'Inference failed mid-stream: $e';
      _available = false;
      return null;
    }
  }

  /// Releases native resources. Worker is unusable after this call.
  Future<void> dispose() async {
    _engine = null;
    _available = false;
    await _factory.dispose();
  }
}
