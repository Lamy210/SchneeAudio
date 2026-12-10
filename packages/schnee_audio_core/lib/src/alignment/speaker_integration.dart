/// Conservative cross-chunk speaker-ID integration (ML-03, P1).
///
/// Status: P1-conditional pure-Dart logic. In P0 the pipeline keeps
/// `UNKNOWN` (docs/technical-proposal-v0.2.md Section 5, ML-03). This
/// implementation exists so the merging rules are testable before any
/// embedding model is approved; the similarity threshold is a required
/// caller parameter (PoC-calibrated value, [UNKNOWN] today) and there
/// is deliberately no default.
///
/// Rules (docs/design/pipeline-and-timemap.md Section 4):
/// - Unknown inputs (UNKNOWN id, null confidence, or overlap-flagged)
///   are never merged and never become cluster representatives.
/// - Embeddings from different modelIds are NEVER compared.
/// - A candidate whose interval time-overlaps ANY prior input interval
///   (including UNKNOWN ones) cannot join any cluster (cannot-link wins
///   over similarity); it mints a new speaker instead.
/// - Similarity inside [threshold - ambiguousMargin, threshold) is
///   ambiguous: keep UNKNOWN instead of guessing. Joining requires a
///   decisive match: the best cosine reaches the threshold AND beats
///   the runner-up cluster by at least [ambiguousMargin]. A clear
///   winner over another cluster's band therefore joins, while a
///   runner-up within the margin keeps UNKNOWN.
/// - A confidence of exactly 0.0 is a present (if minimal) confidence;
///   only null means unknown.
/// - Scoring uses [linkage] (default first-member, order-dependent by
///   design; centroid/averagePairwise are more drift-robust).
/// - Merged results get `processingRevision + 1`; inputs are not mutated.
library;

import 'dart:math' as math;

import '../pipeline_types.dart';

/// A [SpeakerResult] together with its embedding vector.
class SpeakerEmbedding {
  final SpeakerResult result;
  final List<double> embedding;

  /// The model identity is taken solely from [result.modelId] (single
  /// source of truth): there is deliberately no duplicate field that
  /// could disagree with it.
  String get modelId => result.modelId;

  SpeakerEmbedding({
    required this.result,
    required List<double> embedding,
  }) : embedding = List<double>.unmodifiable(embedding) {
    if (this.embedding.isEmpty) {
      throw ArgumentError.value(embedding, 'embedding', 'must not be empty');
    }
    var normSquared = 0.0;
    for (final v in this.embedding) {
      if (v.isNaN || v.isInfinite) {
        throw ArgumentError.value(
            embedding, 'embedding', 'must contain only finite values');
      }
      normSquared += v * v;
    }
    if (normSquared == 0.0) {
      throw ArgumentError.value(
          embedding, 'embedding', 'zero vector has no cosine direction');
    }
  }
}

/// How a candidate is scored against a cluster.
enum SpeakerLinkage {
  /// Cosine to the FIRST member's embedding (stable, order-dependent;
  /// a drifting speaker can split into multiple clusters).
  firstMember,

  /// Cosine to the (unnormalized) mean direction of all members.
  /// More robust to representative outliers and gradual drift.
  centroid,

  /// Mean cosine to every member embedding. Most robust, highest cost.
  averagePairwise,
}

class _Cluster {
  final String speakerId;
  final String modelId;
  final List<SpeakerResult> members;
  final List<List<double>> memberEmbeddings;
  final List<double> _sum;

  _Cluster(
      this.speakerId, this.modelId, List<double> firstEmbedding, this._linkage)
      : members = <SpeakerResult>[],
        memberEmbeddings = [firstEmbedding],
        _sum = [...firstEmbedding];

  /// First member embedding (dimension reference).
  List<double> get representative => memberEmbeddings.first;

  final SpeakerLinkage _linkage;

  void addEmbedding(List<double> embedding) {
    // firstMember scoring never reads later embeddings; retaining
    // them would only cost memory. Centroid/average need them.
    if (_linkage == SpeakerLinkage.firstMember) return;
    memberEmbeddings.add(embedding);
    for (var i = 0; i < embedding.length; i++) {
      _sum[i] += embedding[i];
    }
  }

  double score(List<double> embedding, SpeakerLinkage linkage) {
    switch (linkage) {
      case SpeakerLinkage.firstMember:
        return _cosine(representative, embedding);
      case SpeakerLinkage.centroid:
        // Degenerate centroid (members cancel out): fall back to the
        // first member instead of becoming invisible via NaN.
        var normSq = 0.0;
        for (final v in _sum) {
          normSq += v * v;
        }
        return normSq == 0.0
            ? _cosine(representative, embedding)
            : _cosine(_sum, embedding);
      case SpeakerLinkage.averagePairwise:
        var total = 0.0;
        for (final m in memberEmbeddings) {
          total += _cosine(m, embedding);
        }
        return total / memberEmbeddings.length;
    }
  }
}

double _cosine(List<double> a, List<double> b) {
  if (a.length != b.length) {
    return double.nan;
  }
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    normA += a[i] * a[i];
    normB += b[i] * b[i];
  }
  if (normA == 0.0 || normB == 0.0) {
    return double.nan;
  }
  // Clamp floating-point overshoot (cosine can compute as 1.0000000002).
  return (dot / (math.sqrt(normA) * math.sqrt(normB))).clamp(-1.0, 1.0);
}

/// Integrates [items] into session-scoped speaker identities.
///
/// [similarityThreshold] and [ambiguousMargin] must be supplied by the
/// caller (PoC calibration pending; no defaults are asserted).
/// Returns results in input order with revisions incremented for
/// merged/re-presented items. New clusters receive `spk-1`, `spk-2`, ...
/// in first-appearance order; ambiguous or unmergeable items keep
/// [SpeakerResult.unknownSpeakerId].
List<SpeakerResult> integrateSpeakers(
  List<SpeakerEmbedding> items, {
  required double similarityThreshold,
  required double ambiguousMargin,
  SpeakerLinkage linkage = SpeakerLinkage.firstMember,
}) {
  if (similarityThreshold.isNaN ||
      similarityThreshold < -1.0 ||
      similarityThreshold > 1.0) {
    throw ArgumentError.value(similarityThreshold, 'similarityThreshold',
        'must be a cosine range value in [-1.0, 1.0]');
  }
  if (ambiguousMargin.isNaN ||
      ambiguousMargin.isInfinite ||
      ambiguousMargin < 0) {
    throw ArgumentError.value(
        ambiguousMargin, 'ambiguousMargin', 'must be non-negative');
  }

  final clusters = <_Cluster>[];
  final out = List<SpeakerResult?>.filled(items.length, null);
  // Every prior input interval (including UNKNOWN/unmergeable ones)
  // participates in cannot-link checks for later items.
  final previousIntervals = <SpeakerResult>[];
  var nextId = 1;

  SpeakerResult withId(SpeakerEmbedding item, String speakerId) {
    final r = item.result;
    return SpeakerResult(
      speakerId: speakerId,
      startPosition: r.startPosition,
      endPosition: r.endPosition,
      confidence: r.confidence,
      modelId: r.modelId,
      processingRevision: r.processingRevision + 1,
      isOverlap: r.isOverlap,
    );
  }

  for (var idx = 0; idx < items.length; idx++) {
    final item = items[idx];
    final r = item.result;
    final unmergeable = r.isUnknown || r.confidence == null || r.isOverlap;
    if (unmergeable) {
      out[idx] = withId(item, SpeakerResult.unknownSpeakerId);
      previousIntervals.add(r);
      continue;
    }

    final overlapsAnyPrevious = previousIntervals.any((m) =>
        r.startPosition < m.endPosition && m.startPosition < r.endPosition);
    _Cluster? bestCluster;
    var bestCosine = double.negativeInfinity;
    var secondCosine = double.negativeInfinity;
    for (final cluster in clusters) {
      if (cluster.modelId != item.modelId ||
          cluster.representative.length != item.embedding.length) {
        continue; // cross-model / dimension mismatch: never compare
      }
      if (overlapsAnyPrevious) {
        continue; // cannot-link against any prior speech interval
      }
      final cosine = cluster.score(item.embedding, linkage);
      if (cosine.isNaN) {
        continue;
      }
      // Track the top two cosines over ALL comparable clusters, so
      // competing-cluster ambiguity can be judged below.
      if (cosine > bestCosine) {
        secondCosine = bestCosine;
        bestCosine = cosine;
        bestCluster = cluster;
      } else if (cosine > secondCosine) {
        secondCosine = cosine;
      }
    }
    // Join only on a decisive match: best reaches the threshold AND
    // beats the runner-up by at least the ambiguous margin (or there
    // is no runner-up). A best score in the ambiguous band, or a
    // runner-up within the margin, keeps UNKNOWN.
    final decisive = bestCluster != null &&
        bestCosine >= similarityThreshold &&
        (secondCosine == double.negativeInfinity ||
            bestCosine - secondCosine >= ambiguousMargin);
    final ambiguous =
        !decisive && bestCosine >= similarityThreshold - ambiguousMargin;

    if (decisive) {
      bestCluster.members.add(r);
      bestCluster.addEmbedding(item.embedding);
      out[idx] = withId(item, bestCluster.speakerId);
    } else if (ambiguous) {
      out[idx] = withId(item, SpeakerResult.unknownSpeakerId);
    } else {
      // No cluster joined (clearly below threshold, or every similar
      // cluster was cannot-linked): mint a new speaker. This never
      // merges across a cannot-link constraint.
      final cluster =
          _Cluster('spk-${nextId++}', item.modelId, item.embedding, linkage)
            ..members.add(r);
      clusters.add(cluster);
      out[idx] = withId(item, cluster.speakerId);
    }
    previousIntervals.add(r);
  }
  return [for (final r in out) r!];
}
