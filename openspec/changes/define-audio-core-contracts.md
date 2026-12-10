# OpenSpec Change: define-audio-core-contracts

- ID: define-audio-core-contracts
- Lane: 1 (Core)
- Status: accepted (v0.2) — implemented (contracts + bounded queue + tests)
- Depends on: technical-proposal-v0.1 Section 5.1, Section 4
- Affected packages: `packages/schnee_audio_core`

## Summary

Define the core data contracts, abstract types, and execution interfaces for the SchneeAudio SDK. This change establishes the foundational contract that all other lanes depend upon.

## Changes

### New Files

| File | Description |
|---|---|
| `docs/design/core-contracts.md` | Detailed specification of PCM/AudioFrame types, TimeMap structure, buffer ownership rules, error hierarchy, cancellation contract, and serial processing graph interface. Written in Japanese. |
| `packages/schnee_audio_core/lib/src/contracts.dart` | Dart skeleton containing abstract classes, records, and enums corresponding to the contract specification. No implementation logic. |
| `packages/schnee_audio_core/pubspec.yaml` | Package manifest with Dart SDK constraint only. No third-party dependencies. |
| `packages/schnee_audio_core/analysis_options.yaml` | Strict analysis options for the core package. |
| `packages/schnee_audio_core/lib/src/pipeline_types.dart` | Section 8/9 types: SpeakerResult, ChunkPlan, VadSegment, ExternalSegment, AlignedSegment, OverlapInfo, ProcessingMetrics. |
| `packages/schnee_audio_core/lib/src/bounded_queue.dart` | InMemoryBoundedQueue (drop policies + drop notification) and SimpleCancellationToken. |
| `packages/schnee_audio_core/test/` | Contract, pipeline-type, and bounded-queue tests (76 tests). |

### Contract Definitions

1. **SampleFormat** - Enum for pcmInt16, pcmInt24, pcmFloat32.
2. **AudioFormat** - Immutable descriptor with sampleRate, channelCount, sampleFormat, streamId, formatRevision.
3. **AudioFrame** - Minimum PCM transfer unit with half-open interval [startPosition, startPosition + sampleCount).
4. **TimeMap / TimeMapEntry** - Piecewise mapping from derived audio to source audio with gap tracking, revision, and input digest.
5. **SchneeAudioError hierarchy** - FormatMismatchError, DataIntegrityError, BufferOverflowError, CancellationError, ResourceExhaustedError, PipelineError.
6. **CancellationToken** - Cooperative cancellation interface.
7. **AudioProcessor** - Abstract single-input/single-output processing node with flush/reset/dispose lifecycle.
8. **BoundedQueue** - Capacity-bounded queue contract with drop policy and mandatory drop notification.

### Acceptance Criteria Mapping

| Criterion | Evidence |
|---|---|
| Time axis unified as sample frame index (int64) | `AudioFrame.startPosition` is `int`; documented as 64-bit in contracts.md Section 2.3 |
| Half-open interval [start, end) explicitly stated | Documented in contracts.md Section 2.3; `endPosition` getter computes exclusive end |
| stream ID and format revision required | `AudioFormat.streamId` and `formatRevision` are required fields with assertions |
| Borrowed view restrictions documented | contracts.md Section 4.1 prohibits unbounded Isolate transfer; `AudioFrame.isOwned` flag exists |
| Strict realtime callback prohibitions included | contracts.md Section 4.2 lists forbidden operations; documented as contract |
| Unsupported formats rejected via structured error | `FormatMismatchError` defined; contracts.md Section 2.1 mandates rejection without implicit conversion |

## Non-Goals

- Implementation logic for DSP, ML, IO, or Flutter integration.
- Third-party OSS dependencies.
- SpeakerResult or ChunkPlan detailed contracts (Lane 5 scope).
- Binary serialization format for TimeMap ([UNKNOWN] UKN-04).
- Static analysis rules for realtime path enforcement ([UNKNOWN] UKN-01).

## Verification Commands

```bash
cd packages/schnee_audio_core
dart pub get
dart analyze
dart test
```

Expected result: `dart analyze` reports no issues; `dart test` passes
(118 tests at time of writing). Additional v0.2 semantics enforced at
construction: negative `TimeMap.resamplerDelaySamples` and overlapping /
unsorted TimeMap entries throw `FormatMismatchError`
(core-contracts.md Sections 3.1, 3.2.1).

## Impact on Public API

This change defines the initial public API surface. All types listed above are intended to be exported from `package:schnee_audio_core/schnee_audio_core.dart`. No breaking changes apply as this is the first definition.

## Cross-Lane Dependencies

- Lane 2 (DSP): Must implement `AudioProcessor` interface; must respect `AudioFormat` contracts.
- Lane 3 (Mobile): Must produce `AudioFrame` instances; must handle `formatRevision` increments on device change.
- Lane 4 (ML): Must accept `CancellationToken`; must not violate realtime callback prohibitions.
- Lane 5 (Pipeline): Must construct `TimeMap` according to the piecewise mapping contract.

## Open Questions

- UKN-01 through UKN-05 are documented in `docs/design/core-contracts.md` Section 8 and remain unresolved pending further investigation by relevant lanes.
