/// Inference worker contracts between the ML layer and the pipeline.
///
/// Implementations (native/ORT-backed) do not live in this package yet:
/// the contracts are fixed first so the pipeline can be tested against
/// fakes. Rules every implementation must follow:
/// - Check [GovernorLease.isRevoked] and the [CancellationToken]
///   between steps; return null (embedding) / throw CancellationError
///   on cancel. A revoked lease means the governor degraded: callers
///   map null to UNKNOWN, never to a guessed identity.
/// - Never do network I/O or model downloads.
/// - Never run on a strict realtime callback thread; the caller
///   (worker isolate / platform layer) owns threading.
/// - Inputs are bounded views of core-owned buffers; implementations
///   must not retain them beyond the call.
library;

import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

/// Offline voice-activity detection over a 16 kHz mono segment.
abstract interface class VadEngine {
  /// Returns speech probabilities per [hopSamples] step plus the
  /// derived segments. Implementations must honor [lease]/[token]
  /// cancellation: when revoked/cancelled mid-run they throw
  /// [CancellationError] instead of returning partial guesses.
  Future<VadEngineResult> detect({
    required Float32List samples16k,
    required int hopSamples,
    required GovernorLease lease,
    required CancellationToken token,
  });
}

/// Result of one VAD pass.
class VadEngineResult {
  /// Per-step speech probabilities in [0, 1].
  final Float32List probabilities;

  /// Step size in samples the probabilities correspond to.
  final int hopSamples;

  const VadEngineResult({
    required this.probabilities,
    required this.hopSamples,
  });

  /// Speech runs via the core hysteresis rule (onset/offset +
  /// min-speech/min-silence post-processing in samples).
  List<VadSegment> segments({
    double onsetThreshold = 0.5,
    double offsetThreshold = 0.35,
    int minSpeechSamples = 4000,
    int minSilenceSamples = 1600,
    double confidence = 0.9,
  }) {
    final runs = hysteresisSpeechRuns(
      probabilities,
      samplesPerStep: hopSamples,
      onsetThreshold: onsetThreshold,
      offsetThreshold: offsetThreshold,
      minSpeechSamples: minSpeechSamples,
      minSilenceSamples: minSilenceSamples,
    );
    return [
      for (final r in runs)
        VadSegment(
          startSample: r.start,
          endSample: r.end,
          confidence: confidence,
          isLowConfidence: false,
        ),
    ];
  }
}

/// Speaker embedding extraction over one speech segment.
abstract interface class EmbeddingExtractor {
  /// Returns the embedding vector, or null when inference is degraded
  /// (revoked lease / cancelled / resource denial). Null MUST be
  /// treated by callers as UNKNOWN, never as a zero vector.
  Future<List<double>?> extract({
    required Float32List samples16k,
    required GovernorLease lease,
    required CancellationToken token,
  });
}
