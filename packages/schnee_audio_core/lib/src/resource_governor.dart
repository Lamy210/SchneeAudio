/// Resource governor: recording-first admission control for
/// [WorkPriority.recording] vs inference/background work.
///
/// Invariants:
/// - Recording work is NEVER denied by this governor (memory pressure
///   or budget exhaustion included); it is only accounted. Dropping
///   recording audio to satisfy a budget would violate the recording
///   contract, so overload is surfaced via [effectivePressure] for
///   callers to degrade inference instead.
/// - Inference/background work is admitted only while slots and the
///   byte budget allow; denial returns null so callers fall back to
///   UNKNOWN / skipped results instead of throwing on the hot path.
/// - [cancelAllInferences] revokes outstanding inference/background
///   leases (cooperative: holders should check [GovernorLease.isRevoked]
///   between steps, mirroring CancellationToken semantics) and never
///   touches recording leases.
/// - Accounting is exactly-once: release after revoke (or double
///   release) does not double-free bytes or slots.
///
/// This class is Pure Dart admission control only. Actual thread
/// pools / native inference limits live in the ML layer and must
/// honor [ResourceBudget.inferenceThreadBudget].
library;

/// Relative priority of a unit of work competing for resources.
enum WorkPriority {
  /// Realtime recording path. Never denied.
  recording,

  /// Model inference (VAD/embedding). Degradable under pressure.
  inference,

  /// Non-audio-critical work (indexing, logging flushes, ...).
  /// First to be denied under pressure.
  background,
}

/// Externally reported resource pressure (e.g. OS memory warning).
enum ResourcePressure { normal, degraded, critical }

/// Byte/slot budget enforced by [ResourceGovernor].
class ResourceBudget {
  /// Total governor-tracked bytes (models + buffers + leases).
  final int memoryBudgetBytes;

  /// Max concurrent inference leases in normal pressure.
  final int maxInferenceSlots;

  /// Advisory total inference thread budget for the ML layer to
  /// distribute across sessions (not enforced by the governor itself,
  /// which counts leases/slots; the ML worker must not exceed it).
  final int inferenceThreadBudget;

  const ResourceBudget({
    required this.memoryBudgetBytes,
    this.maxInferenceSlots = 1,
    this.inferenceThreadBudget = 2,
  });

  /// Low-memory tier: 150 MiB SDK budget (3GB-class devices).
  factory ResourceBudget.tier150() => const ResourceBudget(
        memoryBudgetBytes: 150 * 1024 * 1024,
        maxInferenceSlots: 1,
        inferenceThreadBudget: 2,
      );

  /// Standard tier: 256 MiB SDK budget.
  factory ResourceBudget.tier256() => const ResourceBudget(
        memoryBudgetBytes: 256 * 1024 * 1024,
        maxInferenceSlots: 2,
        inferenceThreadBudget: 4,
      );

  void validate() {
    if (memoryBudgetBytes <= 0) {
      throw ArgumentError.value(
          memoryBudgetBytes, 'memoryBudgetBytes', 'must be > 0');
    }
    if (maxInferenceSlots < 1) {
      throw ArgumentError.value(
          maxInferenceSlots, 'maxInferenceSlots', 'must be >= 1');
    }
    if (inferenceThreadBudget < 1) {
      throw ArgumentError.value(
          inferenceThreadBudget, 'inferenceThreadBudget', 'must be >= 1');
    }
  }
}

/// A granted unit of budget. Release is idempotent.
class GovernorLease {
  final WorkPriority priority;
  final int estimatedBytes;
  final ResourceGovernor _governor;
  bool _active = true;
  bool _revoked = false;

  GovernorLease._(this._governor, this.priority, this.estimatedBytes);

  /// True while the lease holds its bytes/slot.
  bool get isActive => _active;

  /// True after [ResourceGovernor.cancelAllInferences] revoked it.
  bool get isRevoked => _revoked;

  /// Returns bytes/slot to the governor. Idempotent; also a no-op
  /// after revocation (accounting already returned at revoke time).
  void release() {
    if (!_active) return;
    _active = false;
    _governor._release(this);
  }

  void _revoke() {
    if (!_active) return;
    _active = false;
    _revoked = true;
    _governor._release(this);
  }
}

/// Admission controller. See the library doc for invariants.
class ResourceGovernor {
  final ResourceBudget budget;

  ResourcePressure _reported = ResourcePressure.normal;
  int _usedBytes = 0;
  int _inferenceSlotsUsed = 0;
  final Set<GovernorLease> _outstanding = {};

  ResourceGovernor(this.budget) {
    budget.validate();
  }

  /// Pressure reported via [reportPressure].
  ResourcePressure get reportedPressure => _reported;

  /// Effective pressure: reported pressure raised by budget usage
  /// (>= 90% of budget implies at least degraded).
  ResourcePressure get effectivePressure {
    if (_reported == ResourcePressure.critical) {
      return ResourcePressure.critical;
    }
    if (_usedBytes * 10 >= budget.memoryBudgetBytes * 9) {
      return ResourcePressure.degraded;
    }
    return _reported;
  }

  /// Bytes currently held by active leases (if exceeding the budget,
  /// the excess came from never-denied recording leases).
  int get usedBytes => _usedBytes;

  /// Active inference leases (background leases are not slot-counted).
  int get activeInferenceLeases => _inferenceSlotsUsed;

  /// Reports an external pressure signal (e.g. OS memory warning).
  void reportPressure(ResourcePressure pressure) {
    _reported = pressure;
  }

  int get _byteLimit {
    switch (effectivePressure) {
      case ResourcePressure.normal:
        return budget.memoryBudgetBytes;
      case ResourcePressure.degraded:
        return budget.memoryBudgetBytes * 3 ~/ 4;
      case ResourcePressure.critical:
        return 0;
    }
  }

  int get _slotLimit {
    switch (effectivePressure) {
      case ResourcePressure.normal:
        return budget.maxInferenceSlots;
      case ResourcePressure.degraded:
        final half = budget.maxInferenceSlots ~/ 2;
        return half < 1 ? 1 : half;
      case ResourcePressure.critical:
        return 0;
    }
  }

  /// Whether [priority] work would currently be denied by pressure
  /// alone (recording never is).
  bool shouldDegrade(WorkPriority priority) {
    if (priority == WorkPriority.recording) return false;
    final pressure = effectivePressure;
    if (pressure == ResourcePressure.critical) return true;
    if (priority == WorkPriority.background &&
        pressure == ResourcePressure.degraded) {
      return true;
    }
    return false;
  }

  /// Attempts to grant a lease for [estimatedBytes].
  ///
  /// Recording priority is always granted. Inference/background
  /// return null when the byte budget or slot limit denies them
  /// (callers degrade to UNKNOWN/skipped work).
  GovernorLease? tryAcquire({
    required WorkPriority priority,
    required int estimatedBytes,
  }) {
    if (estimatedBytes < 0) {
      throw ArgumentError.value(
          estimatedBytes, 'estimatedBytes', 'must be >= 0');
    }
    if (priority != WorkPriority.recording) {
      if (shouldDegrade(priority)) return null;
      if (priority == WorkPriority.inference &&
          _inferenceSlotsUsed >= _slotLimit) {
        return null;
      }
      if (_usedBytes + estimatedBytes > _byteLimit) return null;
    }
    final lease = GovernorLease._(this, priority, estimatedBytes);
    _outstanding.add(lease);
    _usedBytes += estimatedBytes;
    if (priority == WorkPriority.inference) _inferenceSlotsUsed++;
    return lease;
  }

  void _release(GovernorLease lease) {
    if (!_outstanding.remove(lease)) return;
    _usedBytes -= lease.estimatedBytes;
    if (lease.priority == WorkPriority.inference && _inferenceSlotsUsed > 0) {
      _inferenceSlotsUsed--;
    }
  }

  /// Revokes all outstanding inference/background leases. Recording
  /// leases are unaffected. Revoked leases report
  /// [GovernorLease.isRevoked] and have already returned their
  /// bytes/slot to the budget.
  void cancelAllInferences() {
    for (final lease in List<GovernorLease>.of(_outstanding)) {
      if (lease.priority != WorkPriority.recording) {
        lease._revoke();
      }
    }
  }
}
