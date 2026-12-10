# Design

## Context

This standard-format change restates the legacy file-format ticket
`openspec/changes/define-audio-core-contracts.md` (Lane 1, accepted
v0.2, implemented) and `docs/design/core-contracts.md` (v0.2-draft
rev.3), without adding or changing meaning. The detailed field tables
and clauses remain normative in `docs/design/core-contracts.md`; the
delta spec under `specs/audio-core-contracts/spec.md` restates the
SHALL-level contracts from that document's sections and from the legacy
ticket's acceptance criteria mapping.

The package is `packages/schnee_audio_core`, with a Dart SDK only
dependency. Unresolved items UKN-01 through UKN-05 remain as documented
in `docs/design/core-contracts.md` Section 12; fields marked [UNKNOWN]
there are retained as [UNKNOWN] here and are not filled by guesswork.

## Goals / Non-Goals

**Goals:**
- Establish the foundational data contract (types, time axis, ownership,
  errors, cancellation, processing graph, bounded queue) that Lanes
  2-5 build on.
- Reject unsupported formats and format mismatches with structured
  errors, never by implicit conversion.
- Keep the canonical time axis as the source-audio sample frame index
  so derived results can be restored to source positions via `TimeMap`.

**Non-Goals:**
- Implementation logic for DSP, ML, IO, or Flutter integration.
- Third-party OSS dependencies.
- `SpeakerResult` / `ChunkPlan` detailed contracts beyond the Section 8
  frame (Lane 5 scope) and the Section 9 pipeline interface types.
- A binary serialization format for `TimeMap` ([UNKNOWN] UKN-04).
- Static analysis rules for realtime path enforcement ([UNKNOWN] UKN-01).

## Decisions

- **Time axis and intervals:** The canonical time axis is the source
  sample frame index (64-bit signed integer); intervals are half-open
  `[start, end)`. `AudioFrame.startPosition` is the raw value in the
  frame's own clock; frame-level delay correction is prohibited and
  restoration is entry-relative via `TimeMap`
  (`core-contracts.md` Sections 1, 2.3, 3.2.1).
- **Format identity:** `AudioFormat` is immutable and carries `streamId`
  and `formatRevision`; positions from different streams must not be
  compared directly, and continuity must not be assumed across revisions
  (Section 2.2).
- **Frame length enforcement:** `AudioFrame` construction validates
  `data.length == sampleCount * channelCount * bytesPerSample(...)` and
  throws `FormatMismatchError` on mismatch, rather than relying on
  `assert` or a separate validation API (Section 11).
- **TimeMap integrity:** `entries` is unmodifiable (defensive copy in,
  unmodifiable view out); a new instance with an incremented `revision`
  is required for changes. Negative `resamplerDelaySamples` and
  overlapping / unsorted entries are rejected with
  `FormatMismatchError` at construction (Sections 3.1, 3.2.1, and the
  legacy ticket's verification note). `resamplerDelaySamples` is
  expressed in derived-sample-rate units, applied once in the DSP stage,
  and must not be re-subtracted during entry-relative restoration
  (Section 3.2.1).
- **Error taxonomy:** API precondition violations (range, empty string,
  negative values) use `ArgumentError`; stream / format / `TimeMap`
  structural inconsistencies use `FormatMismatchError` within the
  `SchneeAudioError` hierarchy (Section 5.1). Unsupported formats are
  rejected with a structured error (Section 2.1 names
  `UnsupportedFormatError`; Section 5.1 places unsupported formats under
  `FormatMismatchError`); no new error type is introduced here.
- **Ownership:** Frames are `owned` or `borrowed`. Only owned copies may
  cross Isolate boundaries; borrowed views are limited to callback
  scope, and `owned` disposal is idempotent (Section 4.1).
- **ClippingInfo placement:** `ClippingInfo` is an internal type of
  `schnee_audio_dsp`, not part of the Core contract (Section 10).

## Risks / Trade-offs

- [UNKNOWN] items retained: UKN-01 (static analysis rules for the strict
  realtime path), UKN-02 (TypedData subtype selection), UKN-03 (Isolate
  serialization form), UKN-04 (TimeMap binary persistence), and the
  UKN-05 fields in Section 8 (for example `SpeakerResult.confidence`
  type/range and `ChunkPlan.encodedFormat` / `processingProfile` value
  ranges). The delta spec does not resolve these.
- The delta spec is a thin restatement: exhaustive field tables remain
  in `docs/design/core-contracts.md`, so the two documents must be read
  together; section references in the delta preserve that traceability.
- Strict realtime prohibitions (Section 4.2) are documented contracts;
  enforcement by lint / static analysis is [UNKNOWN] (UKN-01).
