# Proposal

## Why

Define the core data contracts, abstract types, and execution interfaces
for the SchneeAudio SDK. This change establishes the foundational contract
that all other lanes depend upon.

## What Changes

- Define `SampleFormat` (`pcmInt16`, `pcmInt24`, `pcmFloat32`) and the
  immutable `AudioFormat` descriptor (`sampleRate`, `channelCount`,
  `sampleFormat`, `streamId`, `formatRevision`).
- Define `AudioFrame` as the minimum PCM transfer unit, covering the
  half-open interval `[startPosition, startPosition + sampleCount)`.
- Define `TimeMap` / `TimeMapEntry` as the piecewise mapping from derived
  audio to source audio, with gap tracking, revision, and input digest.
- Define the `SchneeAudioError` hierarchy (`FormatMismatchError`,
  `DataIntegrityError`, `BufferOverflowError`, `CancellationError`,
  `ResourceExhaustedError`, `PipelineError`), the cooperative
  `CancellationToken`, and the `AudioProcessor` processing node with
  `flush` / `reset` / `dispose` lifecycle.
- Define `BoundedQueue` with a capacity bound, a drop policy, and
  mandatory drop notification.
- Add `docs/design/core-contracts.md` as the detailed specification of
  PCM / `AudioFrame` types, the `TimeMap` structure, buffer ownership
  rules, the error hierarchy, the cancellation contract, and the serial
  processing graph interface.
- Add the Dart skeleton in `packages/schnee_audio_core`
  (`lib/src/contracts.dart`, `lib/src/pipeline_types.dart`,
  `lib/src/bounded_queue.dart`), the package manifest
  (`pubspec.yaml`, Dart SDK constraint only), strict analysis options,
  and contract / pipeline-type / bounded-queue tests.

## Capabilities

### New Capabilities
- `audio-core-contracts`: Core data contracts for `schnee_audio_core` —
  PCM/AudioFrame types, time axis and half-open intervals, AudioFormat
  descriptor, TimeMap piecewise mapping, buffer ownership, strict
  realtime callback restrictions, structured errors and cooperative
  cancellation, the serial processing graph, the bounded queue, and the
  pipeline interface types defined in `docs/design/core-contracts.md`.

### Modified Capabilities
<!-- No existing capabilities under openspec/specs/; this creates the first canonical spec. -->

## Impact

- Affected package: `packages/schnee_audio_core` (Dart SDK only; no
  third-party dependencies, no implementation logic for DSP, ML, IO, or
  Flutter integration).
- Defines the initial public API surface exported from
  `package:schnee_audio_core/schnee_audio_core.dart`. No breaking
  changes apply, as this is the first definition.
- Cross-lane dependencies: Lane 2 (DSP) must implement `AudioProcessor`
  and respect `AudioFormat` contracts; Lane 3 (Mobile) must produce
  `AudioFrame` instances and handle `formatRevision` increments on
  device change; Lane 4 (ML) must accept `CancellationToken` and must
  not violate realtime callback prohibitions; Lane 5 (Pipeline) must
  construct `TimeMap` according to the piecewise mapping contract.
- Non-goals: detailed `SpeakerResult` / `ChunkPlan` contracts beyond the
  frame defined in `docs/design/core-contracts.md` Sections 8-9 (Lane 5
  scope); a binary serialization format for `TimeMap` ([UNKNOWN] UKN-04);
  static analysis rules for realtime path enforcement ([UNKNOWN] UKN-01).
