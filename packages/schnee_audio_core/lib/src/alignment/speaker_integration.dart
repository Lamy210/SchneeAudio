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
  // Scale by max-abs before accumulating so huge-but-finite values
  // (e.g. 1e200) do not overflow to Inf/Inf = NaN. Zero vectors
  // (max == 0) still yield NaN (no cosine direction).
  var scaleA = 0.0;
  var scaleB = 0.0;
  for (var i = 0; i < a.length; i++) {
    final aa = a[i].abs();
    final bb = b[i].abs();
    if (aa > scaleA) scaleA = aa;
    if (bb > scaleB) scaleB = bb;
  }
  if (scaleA == 0.0 || scaleB == 0.0) {
    return double.nan;
  }
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    final x = a[i] / scaleA;
    final y = b[i] / scaleB;
    dot += x * y;
    normA += x * x;
    normB += y * y;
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
///
/// Input intervals are expected to be time-disjoint: any candidate
/// overlapping a prior interval is cannot-linked (see rules above),
/// so overlapping hop windows of one speech run would be forced
/// apart. Callers should pass non-overlapping segments.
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

/// Cluster-linkage definition for [clusterSpeakersAhc] (offline).
enum AhcLinkage {
  /// Mean pairwise cosine between the two clusters.
  average,

  /// Minimum pairwise cosine (diameter-limited; merges only when
  /// every cross pair is similar). This is the linkage used by
  /// sherpa-onnx FastClustering (with 1-cos threshold 0.5).
  complete,

  /// Cosine between the two cluster mean directions.
  centroid,
}

/// Offline agglomerative hierarchical clustering of speaker
/// embeddings (batch counterpart of the online [integrateSpeakers]).
///
/// Starts from singleton clusters and repeatedly merges the most
/// similar pair of clusters while the best cluster similarity
/// reaches [similarityThreshold]. Rules follow the online contract
/// with one deliberate strengthening: processing is batch and
/// order-independent, so cannot-link applies symmetrically over ALL
/// interval pairs (the online version only sees prior intervals).
/// Unmergeable inputs (UNKNOWN id, null confidence, overlap-flagged)
/// stay UNKNOWN and never merge; a mergeable item whose interval
/// time-overlaps any unmergeable item is blocked and stays a
/// permanent singleton (in the online version such an item mints a
/// cluster that later items may join; here it never merges);
/// embeddings from different modelIds or dimensions are never
/// compared; two clusters whose member intervals time-overlap
/// never merge even at high similarity.
/// Input intervals are therefore expected to be time-disjoint for
/// merging to be possible (overlapping hop windows from one speech
/// run are cannot-linked by design; callers should pass
/// non-overlapping segments). Unlike [integrateSpeakers] there is
/// no ambiguous band: the caller-supplied threshold is decisive.
/// Ties break deterministically toward the pair with the smallest
/// member indices. New speaker IDs are assigned in
/// first-appearance order of each final cluster's earliest member.
/// All outputs get processingRevision + 1; inputs are not mutated.
///
/// Cost: pairwise cosines are cached once, O(n^2 * d) time and
/// O(n^2) memory (n = segment count, d = embedding dim); merge
/// scanning is O(n^3) worst-case lookups. Intended for the segment
/// counts of a single recording (tens to low hundreds). Long
/// recordings should chunk before calling.
List<SpeakerResult> clusterSpeakersAhc(
  List<SpeakerEmbedding> items, {
  required double similarityThreshold,
  AhcLinkage linkage = AhcLinkage.average,
}) {
  if (similarityThreshold.isNaN ||
      similarityThreshold < -1.0 ||
      similarityThreshold > 1.0) {
    throw ArgumentError.value(similarityThreshold, 'similarityThreshold',
        'must be a cosine range value in [-1.0, 1.0]');
  }
  if (items.isEmpty) return const [];

  bool mergeable(int i) {
    final r = items[i].result;
    return !r.isUnknown && r.confidence != null && !r.isOverlap;
  }

  bool overlaps(int a, int b) {
    final ra = items[a].result;
    final rb = items[b].result;
    return ra.startPosition < rb.endPosition &&
        rb.startPosition < ra.endPosition;
  }

  // Blocked: mergeable item overlapping any unmergeable interval.
  // Symmetric batch cannot-link (see doc): order-independent, and
  // the blocked singleton never merges later either.
  final blocked = List<bool>.filled(items.length, false);
  for (var i = 0; i < items.length; i++) {
    if (!mergeable(i)) continue;
    for (var j = 0; j < items.length; j++) {
      if (!mergeable(j) && overlaps(i, j)) {
        blocked[i] = true;
        break;
      }
    }
  }

  // Pairwise cosine cache (null = incomparable: model/dim mismatch).
  final n = items.length;
  final pairCos = List<List<double?>>.generate(
    n,
    (_) => List<double?>.filled(n, null),
  );
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      if (items[i].modelId != items[j].modelId ||
          items[i].embedding.length != items[j].embedding.length) {
        continue;
      }
      final c = _cosine(items[i].embedding, items[j].embedding);
      if (!c.isNaN) {
        pairCos[i][j] = c;
        pairCos[j][i] = c;
      }
    }
  }

  // A recoverable (mergeable, unblocked) cluster carries its members,
  // model/dim identity, and (for centroid linkage) the embedding sum.
  // Blocked singletons are kept as plain member lists that never merge.
  final clusters = <List<int>>[
    for (var i = 0; i < n; i++)
      if (mergeable(i)) [i],
  ];
  List<double>? clusterSum(List<int> members) {
    final first = members.first;
    final modelId = items[first].modelId;
    final dim = items[first].embedding.length;
    final sum = List<double>.filled(dim, 0.0);
    for (final m in members) {
      if (items[m].modelId != modelId || items[m].embedding.length != dim) {
        return null; // heterogeneous cluster: never comparable
      }
      for (var k = 0; k < dim; k++) {
        sum[k] += items[m].embedding[k];
      }
    }
    return sum;
  }

  final sums = <List<double>?>[
    for (final c in clusters)
      linkage == AhcLinkage.centroid ? clusterSum(c) : null,
  ];

  double? clusterSimilarity(int ai, int bi) {
    final a = clusters[ai];
    final b = clusters[bi];
    if (linkage == AhcLinkage.centroid) {
      if (items[a.first].modelId != items[b.first].modelId) return null;
      final ma = sums[ai];
      final mb = sums[bi];
      if (ma == null || mb == null || ma.length != mb.length) return null;
      final c = _cosine(ma, mb);
      return c.isNaN ? null : c;
    }
    double? aggregated;
    var count = 0;
    var total = 0.0;
    for (final i in a) {
      for (final j in b) {
        final c = pairCos[i][j];
        if (c == null) return null;
        count++;
        total += c;
        if (aggregated == null || c < aggregated) aggregated = c;
      }
    }
    return linkage == AhcLinkage.complete ? aggregated : total / count;
  }

  bool mergeForbidden(List<int> a, List<int> b) {
    // Blocked singletons never merge; cross-cluster overlap is
    // cannot-link (checked over all member pairs, so it holds for
    // merged clusters too).
    if (a.length == 1 && blocked[a.first]) return true;
    if (b.length == 1 && blocked[b.first]) return true;
    for (final i in a) {
      for (final j in b) {
        if (overlaps(i, j)) return true;
      }
    }
    return false;
  }

  while (true) {
    double? bestSim;
    var bestA = -1;
    var bestB = -1;
    for (var a = 0; a < clusters.length; a++) {
      for (var b = a + 1; b < clusters.length; b++) {
        if (mergeForbidden(clusters[a], clusters[b])) continue;
        final sim = clusterSimilarity(a, b);
        if (sim == null || sim < similarityThreshold) continue;
        // Strict improvement only: clusters stay ordered by earliest
        // member, so ties resolve to the smallest indices.
        if (bestSim == null || sim > bestSim) {
          bestSim = sim;
          bestA = a;
          bestB = b;
        }
      }
    }
    if (bestA < 0) break;
    final merged = [...clusters[bestA], ...clusters[bestB]];
    clusters[bestA] = merged;
    clusters.removeAt(bestB);
    if (linkage == AhcLinkage.centroid) {
      final sa = sums[bestA];
      final sb = sums[bestB];
      sums[bestA] = (sa != null && sb != null && sa.length == sb.length)
          ? [for (var k = 0; k < sa.length; k++) sa[k] + sb[k]]
          : null;
      sums.removeAt(bestB);
    } else {
      sums.removeAt(bestB);
    }
  }

  clusters.sort((x, y) => x.reduce(math.min).compareTo(y.reduce(math.min)));
  final idByItem = <int, String>{};
  var nextId = 1;
  for (final cluster in clusters) {
    final id = 'spk-${nextId++}';
    for (final m in cluster) {
      idByItem[m] = id;
    }
  }

  return [
    for (var i = 0; i < items.length; i++)
      SpeakerResult(
        speakerId: idByItem[i] ?? SpeakerResult.unknownSpeakerId,
        startPosition: items[i].result.startPosition,
        endPosition: items[i].result.endPosition,
        confidence: items[i].result.confidence,
        modelId: items[i].result.modelId,
        processingRevision: items[i].result.processingRevision + 1,
        isOverlap: items[i].result.isOverlap,
      ),
  ];
}

/// Detects speaker-change points between consecutive sub-window
/// embeddings (embedding-discontinuity SCD).
///
/// [subEmbeddings] are embeddings of consecutive equal sub-windows
/// covering one speech run, in order. Returns the indices `i`
/// (1..n-1) where cosine(sub[i-1], sub[i]) falls below
/// [threshold]: sub[i] starts a new speaker segment. This is the
/// classic embedding-change heuristic (no learned model); the
/// threshold is a caller-calibrated parameter with no asserted
/// default. All embeddings must share one dimension and contain
/// only finite values.
List<int> detectSpeakerChangePoints(
  List<List<double>> subEmbeddings, {
  required double threshold,
}) {
  if (threshold.isNaN || threshold < -1.0 || threshold > 1.0) {
    throw ArgumentError.value(
        threshold, 'threshold', 'must be a cosine in [-1.0, 1.0]');
  }
  if (subEmbeddings.isEmpty) return const [];
  final dim = subEmbeddings.first.length;
  if (dim == 0) {
    throw ArgumentError('sub-embeddings must not be empty');
  }
  for (final e in subEmbeddings) {
    if (e.length != dim) {
      throw ArgumentError('sub-embeddings must share one dimension');
    }
    var normSq = 0.0;
    for (final v in e) {
      if (v.isNaN || v.isInfinite) {
        throw ArgumentError('sub-embeddings must be finite');
      }
      normSq += v * v;
    }
    if (normSq == 0.0) {
      // Consistent with SpeakerEmbedding: a zero vector has no
      // cosine direction and must not be silently skipped.
      throw ArgumentError('sub-embeddings must be non-zero vectors');
    }
  }
  if (subEmbeddings.length < 2) return const [];
  final points = <int>[];
  for (var i = 1; i < subEmbeddings.length; i++) {
    final c = _cosine(subEmbeddings[i - 1], subEmbeddings[i]);
    if (!c.isNaN && c < threshold) points.add(i);
  }
  return List<int>.unmodifiable(points);
}
