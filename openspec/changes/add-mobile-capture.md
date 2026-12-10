# OpenSpec Change: add-mobile-capture

- ID: add-mobile-capture
- Lane: 3 (Mobile)
- Status: proposed — BLOCKED on ADR-009 approval (connection method)
- Depends on: define-audio-core-contracts (implemented)
- Affected packages: `packages/schnee_audio_flutter` (planned; not yet created)

## Summary

Android AudioRecord / iOS AVAudioEngine recording behind Core contracts:
continuous capture, split-to-disk saving with checkpoints, and structured
events for interruption / device change / dropped audio. No code is
written until ADR-009 (FFI vs Platform Channel vs hybrid) is approved by
a human; approval-independent work (ring-buffer contract, session event
model, PoC measurement plan) may proceed first. Detail:
`docs/design/mobile-audio-io.md`, `docs/design/lane-gates.md`.

## Changes

### Planned Files

| File | Description |
|---|---|
| `packages/schnee_audio_flutter/lib/src/recording_session.dart` | Session lifecycle, format revision/discontinuity events. |
| `packages/schnee_audio_flutter/lib/src/chunk_writer.dart` | Split saving with atomic rename + checkpoint recovery (IO-02). |
| Native layer (FFI or hybrid, per ADR-009) | OS realtime callback -> bounded ring buffer; Dart drains off-callback. |

## Acceptance Criteria Mapping

| Criterion | Evidence (when implemented) |
|---|---|
| IO-01 permission-granted capture; interruption/device-change/gap events notified | Device PoC logs (NOT_RUN today) |
| IO-02 split saving, checkpoint recovery, write integrity verified | Corruption/kill tests on device |
| Strict realtime path: no Dart allocation/sync I/O/inference in callback | Native code review + static rules (UKN-01) |
| No dropped audio hidden | Gap events with reasons; missing audio is reported, never masked |

## Non-Goals

- Playback/low-latency bidirectional audio (P1), Oboe adoption (gate per ADR-004).
- Any network/cloud path.

## Verification Commands

```bash
# NOT_RUN until the Flutter package exists and devices are available.
flutter analyze
flutter test
```

## Open Questions

- ADR-009 decision (human approval): pure FFI, hybrid (control via Platform Channel + PCM via shared ring buffer), or Platform Channel only — to be settled by PoC primary measurements (drain allocation/latency/drops), not by assertion.
- MOB-UKN-01..10 in mobile-audio-io.md.
