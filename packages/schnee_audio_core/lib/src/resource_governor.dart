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
///   (Invalid input such as negative estimates throws ArgumentError
///   for every priority; that is the one exception to never-deny.)
/// - [cancelAllInferences] and critical pressure *flag* outstanding
///   inference/background leases revoked, but their bytes/slots are
///   returned only when the holder calls release(). Accounting is
///   therefore cooperative: a holder still inside an atomic native
///   inference may transiently exceed the budget. Holders MUST
///   release in a finally block. Recording leases are never revoked.
/// - Accounting is exactly-once: release after revoke (or double
///   release) frees bytes/slots exactly once. In the saturation
///   regime (estimates beyond the cap), freed capacity is
///   redistributed to still-active clamped leases in insertion
///   order, so accounted totals never under-report in-flight work
///   after a release.
/// - Degraded mode is a cliff with hysteresis: auto-pressure engages
///   at used >= budget - budget/10 (approx. 90%; for budgets
///   under 10 bytes this is effectively the full budget), inference byte limit drops to 75%, so new
///   inference is denied until usage falls back below that
///   threshold (and the reported pressure clears). Inference slots halve (floor 1, so
///   a 1-slot budget never shrinks); background is denied outright.
/// - Background leases are count-capped (2x maxInferenceSlots) even
///   at 0 bytes, so the outstanding set stays bounded.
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

  /// Bytes of the budget reserved for recording leases: inference
  /// admission uses `byteLimit - recordingReserveBytes` as its
  /// ceiling, so a recording surge cannot be starved by inference
  /// holding the whole budget (recording itself stays never-denied
  /// and may exceed the reserve; the reserve only shrinks what
  /// inference may add on top of current usage).
  final int recordingReserveBytes;

  const ResourceBudget({
    required this.memoryBudgetBytes,
    this.maxInferenceSlots = 1,
    this.inferenceThreadBudget = 2,
    this.recordingReserveBytes = 0,
  });

  /// Low-memory tier: 150 MiB SDK budget (3GB-class devices).
  factory ResourceBudget.tier150() => const ResourceBudget(
        memoryBudgetBytes: 150 * 1024 * 1024,
        maxInferenceSlots: 1,
        inferenceThreadBudget: 2,
        recordingReserveBytes: 8 * 1024 * 1024,
      );

  /// Standard tier: 256 MiB SDK budget.
  factory ResourceBudget.tier256() => const ResourceBudget(
        memoryBudgetBytes: 256 * 1024 * 1024,
        maxInferenceSlots: 2,
        inferenceThreadBudget: 4,
        recordingReserveBytes: 8 * 1024 * 1024,
      );

  void validate() {
    if (memoryBudgetBytes <= 0 || memoryBudgetBytes > (1 << 62)) {
      throw ArgumentError.value(
          memoryBudgetBytes, 'memoryBudgetBytes', 'must be in (0, 2^62]');
    }
    if (maxInferenceSlots < 1 || maxInferenceSlots > (1 << 30)) {
      throw ArgumentError.value(
          maxInferenceSlots, 'maxInferenceSlots', 'must be in [1, 2^30]');
    }
    if (recordingReserveBytes < 0 ||
        recordingReserveBytes > memoryBudgetBytes) {
      throw ArgumentError.value(recordingReserveBytes, 'recordingReserveBytes',
          'must be in [0, memoryBudgetBytes]');
    }
    if (inferenceThreadBudget < 1 || inferenceThreadBudget > 1024) {
      throw ArgumentError.value(inferenceThreadBudget, 'inferenceThreadBudget',
          'must be in [1, 1024]');
    }
  }
}

/// A granted unit of budget. Release is idempotent.
class GovernorLease {
  final WorkPriority priority;

  /// Caller-estimated bytes (as requested).
  final int estimatedBytes;

  /// Bytes actually accounted after saturation clamping. Release
  /// returns exactly this amount, keeping accounting consistent
  /// even when estimates saturate the counters.
  int accountedBytes;
  final ResourceGovernor _governor;
  bool _active = true;
  bool _revoked = false;

  GovernorLease._(
      this._governor, this.priority, this.estimatedBytes, this.accountedBytes);

  /// True while the lease holds its bytes/slot (including after
  /// revocation, until [release]).
  bool get isActive => _active;

  /// True after [ResourceGovernor.cancelAllInferences] revoked it.
  bool get isRevoked => _revoked;

  /// Returns bytes/slot to the governor. Idempotent. This is the
  /// ONLY point where accounting is returned, including after
  /// revocation (revoke flags first, release frees).
  void release() {
    if (!_active) return;
    _active = false;
    _governor._release(this);
  }

  void _revoke() {
    // Flag only; accounting returns on release(). After revoke the
    // lease still occupies its slot/bytes until released, so the
    // governor never under-counts work still in flight.
    _revoked = true;
  }
}

/// Admission controller. See the library doc for invariants.
class ResourceGovernor {
  final ResourceBudget budget;

  ResourcePressure _reported = ResourcePressure.normal;
  int _usedBytes = 0;
  int _inferenceSlotsUsed = 0;
  int _backgroundUsed = 0;
  int _recordingBytes = 0;
  int _recordingLeases = 0;
  static const int _saturateCap = 1 << 62;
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
    // Overflow-safe 90% check (no multiplication of usedBytes).
    final budget = this.budget.memoryBudgetBytes;
    // isRecordingOverBudget is mostly subsumed by the total-usage
    // check (recording bytes are part of usedBytes); it is kept as
    // an explicit diagnostic signal for recording-only overruns.
    if (_usedBytes >= budget - budget ~/ 10 || isRecordingOverBudget) {
      return ResourcePressure.degraded;
    }
    return _reported;
  }

  /// Bytes currently held by active leases (if exceeding the budget,
  /// the excess came from never-denied recording leases).
  int get usedBytes => _usedBytes;

  /// Active inference leases (background leases are not slot-counted).
  int get activeInferenceLeases => _inferenceSlotsUsed;

  /// Bytes currently held by (never-denied) recording leases.
  int get recordingBytes => _recordingBytes;

  /// Outstanding recording leases. Recording admission is never
  /// denied, so this is bounded only by caller discipline (leases
  /// are expected to be short-lived per chunk); exceeding
  /// [ResourceBudget.memoryBudgetBytes] in recording bytes alone
  /// raises [effectivePressure] to at least degraded as a leak /
  /// runaway signal.
  int get recordingLeaseCount => _recordingLeases;

  /// True when recording leases alone exceed the byte budget.
  bool get isRecordingOverBudget => _recordingBytes > budget.memoryBudgetBytes;

  /// Reports an external pressure signal (e.g. OS memory warning).
  /// Transitioning to critical revokes outstanding
  /// inference/background leases (flag-only; see [GovernorLease]).
  void reportPressure(ResourcePressure pressure) {
    _reported = pressure;
    if (pressure == ResourcePressure.critical) {
      cancelAllInferences();
    }
  }

  int get _byteLimit {
    switch (effectivePressure) {
      case ResourcePressure.normal:
        return budget.memoryBudgetBytes;
      case ResourcePressure.degraded:
        final b = budget.memoryBudgetBytes;
        return b - b ~/ 4;
      case ResourcePressure.critical:
        return 0;
    }
  }

  int get _backgroundLimit {
    final s = budget.maxInferenceSlots;
    return s > (1 << 30) ? (1 << 31) : s * 2;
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
      if (priority == WorkPriority.background &&
          _backgroundUsed >= _backgroundLimit) {
        return null;
      }
      // Overflow-safe checks before any addition. Inference may
      // not consume the recording reserve.
      final inferenceLimit = _byteLimit > budget.recordingReserveBytes
          ? _byteLimit - budget.recordingReserveBytes
          : 0;
      if (estimatedBytes > inferenceLimit) return null;
      if (_usedBytes > inferenceLimit - estimatedBytes) return null;
    }
    // Saturating accounting: the lease records how many bytes were
    // actually added after clamping, and release returns exactly
    // that many (exactly-once even in the saturation regime).
    final room = _saturateCap - _usedBytes;
    final accounted = estimatedBytes > room ? room : estimatedBytes;
    final lease = GovernorLease._(this, priority, estimatedBytes, accounted);
    _outstanding.add(lease);
    _usedBytes += accounted;
    if (priority == WorkPriority.inference) _inferenceSlotsUsed++;
    if (priority == WorkPriority.background) _backgroundUsed++;
    if (priority == WorkPriority.recording) {
      _recordingBytes += accounted;
      if (_recordingBytes < 0 || _recordingBytes > _saturateCap) {
        _recordingBytes = _saturateCap;
      }
      _recordingLeases++;
    }
    return lease;
  }

  void _release(GovernorLease lease) {
    if (!_outstanding.remove(lease)) return;
    // Redistribution: freed accounted capacity is offered first to
    // still-active leases whose accounted share was clamped at
    // acquire time (saturation), so post-release accounting never
    // under-reports work still in flight. Insertion order keeps
    // this deterministic.
    var freed = lease.accountedBytes;
    for (final other in _outstanding) {
      if (freed <= 0) break;
      final room = other.estimatedBytes - other.accountedBytes;
      if (room <= 0) continue;
      final grant = room > freed ? freed : room;
      other.accountedBytes += grant;
      if (other.priority == WorkPriority.recording) {
        _recordingBytes += grant;
      }
      freed -= grant;
    }
    // Remaining 'freed' returns to the pool; redistributed
    // capacity stays counted under the receiving leases.
    _usedBytes -= freed;
    if (_usedBytes < 0) _usedBytes = 0;
    if (_usedBytes < 0) _usedBytes = 0;
    if (lease.priority == WorkPriority.inference && _inferenceSlotsUsed > 0) {
      _inferenceSlotsUsed--;
    }
    if (lease.priority == WorkPriority.background && _backgroundUsed > 0) {
      _backgroundUsed--;
    }
    if (lease.priority == WorkPriority.recording) {
      _recordingBytes -= lease.accountedBytes;
      if (_recordingBytes < 0) _recordingBytes = 0;
      if (_recordingLeases > 0) _recordingLeases--;
    }
  }

  /// Flags all outstanding inference/background leases revoked.
  /// Recording leases are unaffected. Revoked leases keep their
  /// bytes/slot until the holder calls release() (cooperative
  /// accounting; see [GovernorLease]).
  void cancelAllInferences() {
    for (final lease in List<GovernorLease>.of(_outstanding)) {
      if (lease.priority != WorkPriority.recording) {
        lease._revoke();
      }
    }
  }
}
