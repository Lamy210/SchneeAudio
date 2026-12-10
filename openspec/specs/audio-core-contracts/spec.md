# audio-core-contracts Specification

## Purpose
This capability defines the core data contracts for `schnee_audio_core`:
PCM/AudioFrame types, the sample-frame time axis, TimeMap restoration,
buffer ownership, structured errors, cancellation, the serial
processing graph, and the bounded queue that all SchneeAudio lanes use.

## Requirements
### Requirement: Time Axis and Half-Open Intervals

The SDK SHALL use the source-audio sample frame index (64-bit signed
integer) as the canonical time axis, and SHALL represent intervals as
half-open `[start, end)`. `AudioFrame.startPosition` SHALL be the raw,
uncorrected value in the frame's own clock and SHALL be non-negative;
frame-level delay correction (for example subtracting a resampler delay
from `startPosition`) SHALL NOT be performed, because restoration is
`TimeMap` entry-relative (core-contracts.md Sections 1, 2.3, 3.2.1).

#### Scenario: Frame covers a half-open interval

- **WHEN** an `AudioFrame` has `startPosition` 100 and `sampleCount` 48
- **THEN** its interval is `[100, 148)` with an exclusive end

#### Scenario: Negative start position is rejected

- **WHEN** an `AudioFrame` is created with a negative `startPosition`
- **THEN** creation is rejected with `ArgumentError` as an API precondition violation

### Requirement: AudioFormat Descriptor

`AudioFormat` SHALL be an immutable descriptor with `sampleRate`,
`channelCount`, `sampleFormat`, `streamId`, and `formatRevision`;
format changes SHALL require a new instance with an updated
`formatRevision`, and stream positions SHALL NOT be mixed across
clocks (core-contracts.md Section 2.2).

#### Scenario: Format change creates a new instance

- **WHEN** stream parameters change after device change or interruption
- **THEN** a new `AudioFormat` instance is used with an incremented `formatRevision`

#### Scenario: Stream positions are not mixed

- **WHEN** two frames carry different `streamId` values
- **THEN** their sample positions are not compared directly

#### Scenario: Descriptor fields have their documented constraints

- **WHEN** an `AudioFormat` is created
- **THEN** `sampleRate` is positive, `channelCount` is 1 or 2 in P0, and `streamId` is unique within the session

#### Scenario: Continuity across revisions is not assumed

- **WHEN** two frames carry different `formatRevision` values
- **THEN** continuity between them is not assumed

### Requirement: Supported Sample Formats and Unsupported Format Rejection

`SampleFormat` SHALL support only `pcmInt16`, `pcmInt24`, and
`pcmFloat32` as defined in core-contracts.md Section 2.1. Unsupported
formats (for example Int8, Int32, Float64, A-law, mu-law) SHALL be
rejected with a structured error (`UnsupportedFormatError` per
Section 2.1, in the `FormatMismatchError` family per Section 5.1) and
SHALL NOT be implicitly converted. Int16/Float32 conversion SHALL
apply saturation (clipping) and NaN/Inf validation.

#### Scenario: Unsupported format is rejected without conversion

- **WHEN** an unsupported sample format such as Int32 is presented
- **THEN** it is rejected with a structured error and no implicit conversion occurs

#### Scenario: Conversion validates range and non-finite values

- **WHEN** audio is converted between Int16 and Float32
- **THEN** saturation and NaN/Inf validation are applied

### Requirement: AudioFrame Length Consistency

`AudioFrame` construction SHALL validate that
`data.length == sampleCount * channelCount * bytesPerSample(format.sampleFormat)`
and SHALL throw `FormatMismatchError` on mismatch, as decided in
core-contracts.md Section 11 (constructor validation with a structured
error, not `assert`-only or a separate optional validation API).

#### Scenario: Matching length is accepted

- **WHEN** `data.length` equals `sampleCount * channelCount * bytesPerSample(format.sampleFormat)`
- **THEN** the `AudioFrame` is created successfully

#### Scenario: Mismatching length throws at construction

- **WHEN** `data.length` does not equal the expected length
- **THEN** construction throws `FormatMismatchError`

### Requirement: TimeMap Piecewise Mapping

`TimeMap` SHALL hold a piecewise derived-to-source mapping with
sorted, non-overlapping entries, `gapBefore` gap tracking, per-clock
sample rates, unmodifiable `entries`, and `revision` / `inputDigest`
integrity (core-contracts.md Sections 3.1, 3.2, 3.2.1).

#### Scenario: Entry-relative restoration without double delay correction

- **WHEN** a derived position `d` inside an entry is restored to the source clock
- **THEN** the source position is computed entry-relatively as `sourceStart + floor((d - derivedStart) * sourceSampleRate / derivedSampleRate)` and `resamplerDelaySamples` is not subtracted again

#### Scenario: Invalid TimeMap construction is rejected

- **WHEN** a `TimeMap` is constructed with negative `resamplerDelaySamples` or overlapping / unsorted entries
- **THEN** construction throws `FormatMismatchError`

#### Scenario: Digest mismatch is rejected

- **WHEN** input does not match `TimeMap.inputDigest`
- **THEN** the input is rejected with `DataIntegrityError`

#### Scenario: Entries use their own clocks and record gaps

- **WHEN** entries with different derived and source sample rates record a deleted source interval
- **THEN** derived fields use the derived rate, source fields use the source rate, and `gapBefore` records the gap (null when contiguous)

#### Scenario: Entries are immutable and revisioned

- **WHEN** a `TimeMap` is reprocessed or changed
- **THEN** a new instance with an incremented `revision` is used and the original `entries` cannot be modified externally

#### Scenario: Deleted audio is not claimed restorable

- **WHEN** a gap was removed by compaction
- **THEN** the removed audio signal is not claimed to be restorable

### Requirement: Buffer Ownership and Isolate Transfer

Frames SHALL be `owned` or `borrowed` (`AudioFrame.isOwned`): borrowed
views SHALL be limited to callback scope and SHALL NOT cross Isolate
boundaries directly — only owned copies SHALL cross — and `owned`
disposal SHALL be idempotent with no double-free (Section 4.1).

#### Scenario: Borrowed view does not cross Isolate boundary directly

- **WHEN** a borrowed frame would be sent to another Isolate
- **THEN** an owned copy is required instead of transferring the borrowed view

#### Scenario: Owned disposal is idempotent

- **WHEN** an owned frame is disposed more than once
- **THEN** no double-free occurs

#### Scenario: Borrowed data is not mutated and copies are counted

- **WHEN** a borrowed view is used inside its callback scope
- **THEN** the original owner data is not mutated during the borrow and buffer copy counts are recorded as metrics

### Requirement: Strict Realtime Callback Restrictions

In strict realtime callbacks (OS audio threads such as Android
AudioRecord callback and iOS AVAudioEngine render block), the SDK
SHALL NOT perform Dart heap allocation, synchronous I/O, ML inference,
garbage-collection-inducing operations, or lock acquisition/waiting.
The strict realtime path SHALL only write to native memory and enqueue
into a bounded ring buffer, and `AudioProcessor.process` SHALL NOT be
called on that path (core-contracts.md Sections 4.2, 6.1).

#### Scenario: Prohibited operations stay off the realtime path

- **WHEN** code runs inside an OS audio callback
- **THEN** it performs no allocation, synchronous I/O, inference, GC-inducing work, or lock waiting

#### Scenario: Compliant realtime path only enqueues

- **WHEN** audio arrives on the strict realtime path
- **THEN** only native-memory writes and bounded ring-buffer enqueue occur

### Requirement: Structured Errors and Cooperative Cancellation

SDK errors SHALL use the structured `SchneeAudioError` hierarchy of
Section 5.1 (`FormatMismatchError`, `DataIntegrityError`,
`BufferOverflowError`, `CancellationError`, `ResourceExhaustedError`,
`PipelineError`, `ModelNotPlacedError`, `ModelDigestMismatchError`)
with structured context, and processing SHALL accept a cooperative
`CancellationToken` (Section 5.2).

#### Scenario: Format mismatch throws immediately

- **WHEN** a format mismatch is detected
- **THEN** `FormatMismatchError` is thrown immediately and no implicit conversion is attempted

#### Scenario: Cancelled token stops before the next step

- **WHEN** a `CancellationToken` is already cancelled
- **THEN** processing does not advance to the next step and `CancellationError` is returned cooperatively, with resources released via finally / dispose patterns

#### Scenario: Precondition and structural errors are distinguished

- **WHEN** an API precondition such as a negative value is violated, versus a stream / format / TimeMap structure is inconsistent
- **THEN** the former raises `ArgumentError` and the latter raises `FormatMismatchError`, neither swallowed unhandled

#### Scenario: Model placement errors are structured

- **WHEN** a model file is missing or its digest mismatches
- **THEN** `ModelNotPlacedError` or `ModelDigestMismatchError` is raised as a structured SDK error

### Requirement: Serial Processing Graph

`AudioProcessor` SHALL be a single-input / single-output node
(`process`, `flush`, `reset`, `dispose`) with declared input/output
format contracts; P0 SHALL support only serial chains and simple
splits (core-contracts.md Section 6).

#### Scenario: Disposed processor is not reused

- **WHEN** a processor has been disposed
- **THEN** the same instance is not reused for processing

#### Scenario: Inter-node mismatch detected at construction

- **WHEN** a processing graph connects nodes with incompatible formats
- **THEN** the mismatch is detected at construction with `FormatMismatchError`

#### Scenario: Null format contracts and chain head

- **WHEN** `requiredInputFormat` is null, `outputFormat` is null, or a chain is built
- **THEN** any input format is accepted, the output format follows the input, and the chain's input contract follows its head node

#### Scenario: Non-serial topologies are out of P0 scope

- **WHEN** an arbitrary DAG, cycle, or dynamic reconfiguration is proposed in P0
- **THEN** it is outside the supported serial chain / simple split scope

### Requirement: Bounded Queue and Ring Buffer

`BoundedQueue` SHALL be capacity-bounded with a drop policy
(`dropOldest`, `dropNewest`, `reject`; default `reject`) and mandatory
drop notification; `RingBuffer` SHALL be fixed-length with atomic
pointers and over/underrun counters (core-contracts.md Section 7).

#### Scenario: Full queue follows the default reject policy

- **WHEN** an enqueue is attempted on a full queue under the default policy
- **THEN** the enqueue is rejected and no silent drop occurs

#### Scenario: Drop emits a notification

- **WHEN** the configured drop policy discards an item from a full queue
- **THEN** a drop notification event is emitted

#### Scenario: Full queue surfaces overflow or the configured policy

- **WHEN** a bounded queue at capacity receives an enqueue
- **THEN** it returns `BufferOverflowError` or applies the configured drop policy, never a silent drop

#### Scenario: Ring buffer overruns are counted and notified

- **WHEN** the fixed-length ring buffer overruns or underruns
- **THEN** the condition is recorded in a counter and notified as an event

### Requirement: Pipeline Interface Types

`schnee_audio_core` SHALL define `SpeakerResult`, `ChunkPlan`,
`VadSegment`, `ExternalSegment`, `AlignedSegment`, `OverlapInfo`, and
`ProcessingMetrics` (core-contracts.md Sections 8-9), retaining
[UNKNOWN] fields as [UNKNOWN] rather than filling them by guesswork.

#### Scenario: Cross-model embeddings are not compared

- **WHEN** two `SpeakerResult` values carry different `modelId` values
- **THEN** their embeddings are not compared directly

#### Scenario: External text is preserved and ambiguity is explicit

- **WHEN** alignment restores an `ExternalSegment` across a gap
- **THEN** the resulting `AlignedSegment` keeps the original text byte-for-byte and marks the result ambiguous with `isAmbiguous`

#### Scenario: Overlap is an event, not an error

- **WHEN** derived segments overlap
- **THEN** an `OverlapInfo` event is reported and the original results are retained

#### Scenario: VadSegment uses the source clock and retention is kept

- **WHEN** a low-confidence `VadSegment` is retained for compaction
- **THEN** its `[startSample, endSample)` interval uses the source clock with `startSample < endSample` and is retained by compaction

#### Scenario: ChunkPlan execution is the app's responsibility

- **WHEN** the SDK returns a `ChunkPlan` and its corresponding files
- **THEN** writing or sending them remains the app's responsibility, not the SDK's

