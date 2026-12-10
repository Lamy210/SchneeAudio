import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

ResourceGovernor gov({int bytes = 1000, int slots = 2}) => ResourceGovernor(
      ResourceBudget(
        memoryBudgetBytes: bytes,
        maxInferenceSlots: slots,
        inferenceThreadBudget: 2,
      ),
    );

void main() {
  group('ResourceGovernor', () {
    test('recording is never denied, even over budget or critical', () {
      final g = gov(bytes: 100);
      final big =
          g.tryAcquire(priority: WorkPriority.recording, estimatedBytes: 5000);
      expect(big, isNotNull);
      g.reportPressure(ResourcePressure.critical);
      expect(g.tryAcquire(priority: WorkPriority.recording, estimatedBytes: 10),
          isNotNull);
    });

    test('inference denied over byte budget and slot limit', () {
      final g = gov(bytes: 300, slots: 1);
      final a =
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 200);
      expect(a, isNotNull);
      // Slot exhausted.
      expect(g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 1),
          isNull);
      a!.release();
      // Over budget.
      expect(
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 301),
          isNull);
      expect(
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 300),
          isNotNull);
    });

    test('critical pressure denies inference and background', () {
      final g = gov();
      g.reportPressure(ResourcePressure.critical);
      expect(g.shouldDegrade(WorkPriority.inference), isTrue);
      expect(g.shouldDegrade(WorkPriority.background), isTrue);
      expect(g.shouldDegrade(WorkPriority.recording), isFalse);
      expect(g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 1),
          isNull);
      expect(g.tryAcquire(priority: WorkPriority.background, estimatedBytes: 1),
          isNull);
    });

    test('degraded pressure halves slots and denies background', () {
      final g = gov(bytes: 10000, slots: 4);
      g.reportPressure(ResourcePressure.degraded);
      expect(g.tryAcquire(priority: WorkPriority.background, estimatedBytes: 1),
          isNull);
      final a =
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 1);
      final b =
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 1);
      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 1),
          isNull); // 4 slots halved to 2
    });

    test('near-budget usage auto-raises effective pressure', () {
      final g = gov(bytes: 1000, slots: 4);
      g.tryAcquire(priority: WorkPriority.recording, estimatedBytes: 900);
      expect(g.reportedPressure, ResourcePressure.normal);
      expect(g.effectivePressure, ResourcePressure.degraded);
    });

    test('cancelAllInferences revokes inference only; accounting once', () {
      final g = gov(bytes: 1000, slots: 2);
      final rec =
          g.tryAcquire(priority: WorkPriority.recording, estimatedBytes: 100)!;
      final inf =
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 200)!;
      expect(g.usedBytes, 300);
      g.cancelAllInferences();
      expect(inf.isRevoked, isTrue);
      // Cooperative accounting: revoked lease still holds bytes/slot
      // until the holder releases (never under-count in-flight work).
      expect(inf.isActive, isTrue);
      expect(rec.isRevoked, isFalse);
      expect(rec.isActive, isTrue);
      expect(g.usedBytes, 300);
      expect(g.activeInferenceLeases, 1);
      inf.release();
      expect(g.usedBytes, 100);
      expect(g.activeInferenceLeases, 0);
      // Double release after revoke must not double-free.
      inf.release();
      expect(g.usedBytes, 100);
      rec.release();
      rec.release();
      expect(g.usedBytes, 0);
    });

    test('huge estimates saturate instead of wrapping negative', () {
      final g = gov(bytes: 1000, slots: 2);
      final rec = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807);
      expect(rec, isNotNull);
      expect(g.usedBytes, greaterThanOrEqualTo(0));
      expect(g.effectivePressure, ResourcePressure.degraded);
      // Inference with huge estimate is denied, never wraps to allowed.
      expect(
          g.tryAcquire(
              priority: WorkPriority.inference,
              estimatedBytes: 9223372036854775807),
          isNull);
    });

    test('background leases are count-capped even at 0 bytes', () {
      final g = gov(bytes: 100000, slots: 2);
      for (var i = 0; i < 4; i++) {
        expect(
            g.tryAcquire(priority: WorkPriority.background, estimatedBytes: 0),
            isNotNull);
      }
      expect(g.tryAcquire(priority: WorkPriority.background, estimatedBytes: 0),
          isNull);
    });

    test('critical transition auto-revokes inference leases', () {
      final g = gov();
      final inf =
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 10)!;
      final rec =
          g.tryAcquire(priority: WorkPriority.recording, estimatedBytes: 10)!;
      g.reportPressure(ResourcePressure.critical);
      expect(inf.isRevoked, isTrue);
      expect(rec.isRevoked, isFalse);
    });

    test('recording reserve shrinks inference ceiling only', () {
      final g = ResourceGovernor(
        const ResourceBudget(
          memoryBudgetBytes: 1000,
          maxInferenceSlots: 4,
          inferenceThreadBudget: 2,
          recordingReserveBytes: 200,
        ),
      );
      // Inference ceiling is 800, not 1000.
      expect(
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 801),
          isNull);
      final ok =
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 800);
      expect(ok, isNotNull);
      ok!.release();
      // Recording is unaffected by the reserve.
      expect(
          g.tryAcquire(priority: WorkPriority.recording, estimatedBytes: 5000),
          isNotNull);
      expect(
          () => ResourceGovernor(
                const ResourceBudget(
                    memoryBudgetBytes: 100, recordingReserveBytes: 101),
              ),
          throwsArgumentError);
    });

    test('reserve and degraded pressure combine (boundary)', () {
      final g = ResourceGovernor(
        const ResourceBudget(
          memoryBudgetBytes: 1000,
          maxInferenceSlots: 4,
          inferenceThreadBudget: 2,
          recordingReserveBytes: 200,
        ),
      );
      g.reportPressure(ResourcePressure.degraded);
      // Degraded limit = 1000 - 250 = 750; minus reserve 200 => 550.
      expect(
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 551),
          isNull);
      final ok =
          g.tryAcquire(priority: WorkPriority.inference, estimatedBytes: 550);
      expect(ok, isNotNull);
      ok!.release();
      // Recording still admitted beyond the combined ceiling.
      expect(
          g.tryAcquire(priority: WorkPriority.recording, estimatedBytes: 900),
          isNotNull);
    });

    test('saturation accounting stays consistent on release', () {
      final g = gov(bytes: 1000, slots: 2);
      final a = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807)!;
      final b = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807)!;
      expect(g.recordingLeaseCount, 2);
      expect(a.accountedBytes, greaterThan(0));
      a.release();
      // Redistribution: b (clamped to 0 at acquire) now holds the
      // freed capacity up to its estimate.
      expect(g.recordingLeaseCount, 1);
      expect(b.accountedBytes, 1 << 62);
      expect(g.usedBytes, b.accountedBytes);
      expect(g.recordingBytes, b.accountedBytes);
      b.release();
      expect(g.usedBytes, 0);
      expect(g.recordingBytes, 0);
    });

    test('saturation redistribution with max-int estimates', () {
      final g = ResourceGovernor(ResourceBudget.tier150());
      final a = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807)!;
      final b = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807)!;
      expect(b.accountedBytes, 0);
      a.release();
      // Freed capacity redistributes to the still-active lease:
      // accounting must not under-report in-flight work.
      expect(b.accountedBytes, 1 << 62);
      expect(g.usedBytes, b.accountedBytes);
      expect(g.recordingBytes, b.accountedBytes);
      expect(g.effectivePressure, ResourcePressure.degraded);
      b.release();
      expect(g.usedBytes, 0);
    });

    test('redistribution order across multiple clamped leases', () {
      final g = ResourceGovernor(ResourceBudget.tier150());
      final a = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807)!;
      final b = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807)!;
      final c = g.tryAcquire(
          priority: WorkPriority.recording,
          estimatedBytes: 9223372036854775807)!;
      expect(b.accountedBytes, 0);
      expect(c.accountedBytes, 0);
      a.release();
      // Insertion order: b receives the full freed capacity first.
      expect(b.accountedBytes, 1 << 62);
      expect(c.accountedBytes, 0);
      expect(g.usedBytes, 1 << 62);
      b.release();
      expect(c.accountedBytes, 1 << 62);
      c.release();
      expect(g.usedBytes, 0);
    });

    test('tiers and validation', () {
      expect(ResourceBudget.tier150().memoryBudgetBytes, 150 * 1024 * 1024);
      expect(ResourceBudget.tier256().memoryBudgetBytes, 256 * 1024 * 1024);
      expect(ResourceBudget.tier256().maxInferenceSlots, 2);
      expect(() => ResourceGovernor(const ResourceBudget(memoryBudgetBytes: 0)),
          throwsArgumentError);
      final g = gov();
      expect(
          () => g.tryAcquire(
              priority: WorkPriority.inference, estimatedBytes: -1),
          throwsArgumentError);
    });
  });

  invariantTests();
}

void invariantTests() {
  test('randomized operation sequence preserves accounting invariants', () {
    // Deterministic LCG-driven operation fuzz. This checks internal
    // accounting consistency (used == sum of active accounted shares);
    // exact redistribution amounts are pinned by dedicated tests above.
    final g = ResourceGovernor(
      const ResourceBudget(
          memoryBudgetBytes: 4096,
          maxInferenceSlots: 3,
          inferenceThreadBudget: 2),
    );
    var seed = 1234567;
    int next() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed;
    }

    final leases = <GovernorLease>[];
    for (var step = 0; step < 600; step++) {
      final op = next() % 5;
      final prio = WorkPriority.values[next() % 3];
      final est = next() % 45 == 0 ? 9223372036854775807 : next() % 900;
      if (op <= 1) {
        final lease = g.tryAcquire(priority: prio, estimatedBytes: est);
        if (lease != null) leases.add(lease);
      } else if (op == 2 && leases.isNotEmpty) {
        leases.removeAt(next() % leases.length).release();
      } else if (op == 3) {
        g.cancelAllInferences();
      } else {
        g.reportPressure(ResourcePressure.values[next() % 3]);
        if (g.reportedPressure == ResourcePressure.critical &&
            next() % 2 == 0) {
          g.reportPressure(ResourcePressure.normal);
        }
      }
      // Invariants after every step.
      final activeBytes = leases
          .where((l) => l.isActive)
          .fold<int>(0, (a, l) => a + l.accountedBytes);
      expect(g.usedBytes, activeBytes, reason: 'step $step');
      // Independent saturation model: total accounted must equal
      // min(sum of active estimates, cap) computed from estimates
      // alone (not from governor-reported accountedBytes).
      var modelSum = 0;
      const cap = 1 << 62;
      for (final l in leases.where((l) => l.isActive)) {
        final room = cap - modelSum;
        modelSum += l.estimatedBytes < room ? l.estimatedBytes : room;
      }
      expect(g.usedBytes, modelSum, reason: 'saturated sum step $step');
      for (final l in leases.where((l) => l.isActive)) {
        expect(l.accountedBytes, lessThanOrEqualTo(l.estimatedBytes),
            reason: 'accounted<=estimated step $step');
      }
      final activeRec = leases
          .where((l) => l.isActive && l.priority == WorkPriority.recording)
          .toList();
      expect(g.recordingBytes,
          activeRec.fold<int>(0, (a, l) => a + l.accountedBytes),
          reason: 'recordingBytes step $step');
      expect(g.recordingLeaseCount, activeRec.length,
          reason: 'recordingLeaseCount step $step');
      expect(g.usedBytes, greaterThanOrEqualTo(0), reason: 'step $step');
      expect(g.activeInferenceLeases, greaterThanOrEqualTo(0));
      final activeInf = leases
          .where((l) => l.isActive && l.priority == WorkPriority.inference)
          .length;
      expect(g.activeInferenceLeases, activeInf, reason: 'step $step');
      expect(g.effectivePressure, isNotNull);
    }
    for (final l in leases) {
      l.release();
    }
    expect(g.usedBytes, 0);
    expect(g.activeInferenceLeases, 0);
    expect(g.recordingLeaseCount, 0);
  });
}
