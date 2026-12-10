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
  /// Samples are Float32 at 16 kHz mono (defensive copy,
  /// unmodifiable view semantics via copy-on-construct).
  final Float32List samples16k;

  /// Originating stream identity (see core stream contract).
  final String streamId;

  /// Format revision of [samples16k] on that stream.
  final int formatRevision;

  /// Absolute sample position of samples16k[0] in the original clock.
  final int baseSamplePosition;

  InferenceChunk({
    required Float32List samples16k,
    required this.streamId,
    required this.formatRevision,
    required this.baseSamplePosition,
  }) : samples16k = Float32List.fromList(samples16k) {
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
  /// Returns per-step speech probabilities for [chunk].
  /// See the library doc for cancellation semantics.
  Future<VadEngineResult> detect({
    required InferenceChunk chunk,
    required int hopSamples,
    required GovernorLease lease,
    required CancellationToken token,
  });
}

/// Result of one VAD pass.
class VadEngineResult {
  /// Per-step speech probabilities in [0, 1] (defensive copy,
  /// unmodifiable).
  final List<double> probabilities;

  /// Step size in samples the probabilities correspond to.
  final int hopSamples;

  VadEngineResult(
      {required List<double> probabilities, required this.hopSamples})
      : probabilities = List<double>.unmodifiable(_validated(probabilities)) {
    if (hopSamples <= 0) {
      throw ArgumentError.value(hopSamples, 'hopSamples', 'must be > 0');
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
  /// compaction. Returns an unmodifiable list positioned relative
  /// to the chunk start (add `baseSamplePosition` for the
  /// original clock).
  List<VadSegment> segments({
    double onsetThreshold = 0.5,
    double offsetThreshold = 0.35,
    int minSpeechSamples = 4000,
    int minSilenceSamples = 1600,
  }) {
    final runs = hysteresisSpeechRuns(
      probabilities,
      samplesPerStep: hopSamples,
      onsetThreshold: onsetThreshold,
      offsetThreshold: offsetThreshold,
      minSpeechSamples: minSpeechSamples,
      minSilenceSamples: minSilenceSamples,
    );
    return List<VadSegment>.unmodifiable([
      for (final r in runs)
        VadSegment(
          startSample: r.start,
          endSample: r.end,
          confidence: _meanProb(r.start, r.end),
          isLowConfidence: _meanProb(r.start, r.end) < onsetThreshold,
        ),
    ]);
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

/// One embedding result, carrying its model identity.
class EmbeddingResult {
  /// Model that produced [vector] (must match the manifest id used
  /// at integration time; cross-model vectors are never compared).
  final String modelId;

  /// Embedding vector (defensive copy, unmodifiable, finite, non-zero).
  final List<double> vector;

  EmbeddingResult({required this.modelId, required List<double> vector})
      : vector = List<double>.unmodifiable(_validated(modelId, vector));

  static List<double> _validated(String modelId, List<double> v) {
    if (modelId.isEmpty) {
      throw ArgumentError.value(modelId, 'modelId', 'must not be empty');
    }
    if (v.isEmpty) {
      throw ArgumentError.value(v, 'vector', 'must not be empty');
    }
    var normSq = 0.0;
    for (final x in v) {
      if (x.isNaN || x.isInfinite) {
        throw ArgumentError.value(x, 'vector', 'must be finite');
      }
      normSq += x * x;
    }
    if (normSq == 0.0) {
      throw ArgumentError.value(v, 'vector', 'must be non-zero');
    }
    return v;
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
