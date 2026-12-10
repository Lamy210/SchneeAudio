# Design

## Context

This standard-format change restates the legacy file-format ticket
`openspec/changes/add-dsp-and-wav.md` (Lane 2, proposed — Pure Dart
implemented including the streaming resampler; formal adoption gate
= ADR-010 device performance, NOT_RUN; depends on
`define-audio-core-contracts`, implemented) and
`docs/design/dsp-pipeline.md` (v0.2-draft, 2026-12-10), together with
the Lane 2 rows of `docs/design/lane-gates.md` and ADR-010
(`docs/adr/adr-010-pure-dart-resampler-first.md`), without adding or
changing meaning. The detailed tables and clauses remain normative
in `docs/design/dsp-pipeline.md`; the delta spec under
`specs/dsp-and-wav/spec.md` restates the SHALL-level contracts from
that document's sections and from the legacy ticket's acceptance
criteria mapping.

The package is `packages/schnee_audio_dsp`, depending only on
`schnee_audio_core` (path). Because the ADR-010 G5 device-performance
gate is NOT_RUN, this change stays active in standard format and is
not archived. Unresolved items DSP-UKN-01 through DSP-UKN-10 remain
as documented in `docs/design/dsp-pipeline.md` Section 10; fields
marked [UNKNOWN] there are retained as [UNKNOWN] here and are not
filled by guesswork.

## Goals / Non-Goals

**Goals:**
- Provide the Pure Dart DSP utilities required by Lane 2 with no
  third-party dependency: PCM conversion, stereo downmix, gain with
  clipping diagnostics, peak/RMS/dBFS measurement, PCM16 WAV subset
  I/O, exact rational resample-count math, and the streaming
  polyphase resampler.
- Reject unsupported formats, unsupported rates/channels, and
  corrupt WAV input with structured errors, never by implicit
  conversion.
- Keep resample output counts and positions on the fixed rational
  floor rule, with zero-phase timestamp alignment, so results stay
  consistent with `TimeMap` (Core contract Section 3.2.1).

**Non-Goals:**
- Native resamplers as product dependencies (SpeexDSP excluded per
  ADR-010, benchmark comparison only; reconsidered only if the Pure
  Dart device-performance gate fails).
- FFT/STFT (P1), Opus/FLAC (P1), and WebRTC AEC/AGC/NS (P1)
  (`docs/design/dsp-pipeline.md` Sections 5 and 9.4).
- Any network access.
- Channel upmix (mono to stereo) and any downmix beyond the
  specified stereo-to-mono downmix, channel counts above 2, and
  arbitrary sample-rate conversion outside the P0 resampler rate set.
- 44.1kHz WAV: 44.1kHz remains outside the PCM16 WAV subset
  (resampler-only rate).

## Decisions

- **PCM conversion (DSP-01):** Int16 to Float32 divides by 32768.0
  (range always within [-1.0, 32767/32768.0]); Float32 to Int16
  rejects NaN/Infinity with `FormatMismatchError` (no implicit zero
  replacement), clamps to [-1.0, 1.0], and scales asymmetrically
  (non-negative by 32767, negative by 32768, matching WAV PCM16),
  rounding after scaling (Section 2.1). Int24 is 3-byte
  little-endian with sign extension over 8388608.0. Int16/Int24
  conversion is direct (shift by 8 bits, truncation on narrowing,
  no Float32 round-trip) (Section 2.1).
- **Downmix (DSP-01):** Only stereo (2ch) to mono (1ch) is supported
  in P0; `mono[n] = (left[n] + right[n]) / 2.0` in float space, with
  saturation when converting back to Int16. Inputs with 3+ channels
  or an LFE channel are rejected with `FormatMismatchError`
  (Section 2.2).
- **Frame format contract:** Every conversion emits a new
  `AudioFormat` instance; when `sampleRate`, `channelCount`, or
  `sampleFormat` changes, `formatRevision` is incremented.
  `streamId` is preserved for the same stream, and the converted
  `startPosition` is recomputed in the output clock, with the
  conversion recorded in `TimeMap` (Section 2.3).
- **Levels and clipping:** All gain/peak/RMS/dBFS math is in
  normalized Float32 space [-1.0, 1.0] (Int16 input is decoded
  first), with no window function in P0 (rectangular; Section 4.2).
  Gain is linear (`10^(dB/20)` from dB), saturates to [-1.0, 1.0],
  and reports every clipping event in `ClippingInfo` (clipped
  sample count, maximum excess, first clipping position), never
  silently (Sections 4.1, 4.3). Overall RMS uses all channel
  samples (frame count × channel count) as the denominator
  (Section 4.1). Silence returns the -200.0 dBFS floor instead of
  -infinity, and NaN/Infinity input is rejected with
  `FormatMismatchError` (Section 4.1). `ClippingInfo` is a
  `schnee_audio_dsp`-internal diagnostic type, not part of the Core
  contract (Core contract Section 10).
- **WAV subset (DSP-02):** Only the minimum PCM16 subset is read or
  written: `RIFF`/`WAVE`, one 16-byte `fmt ` chunk (AudioFormat 1,
  16 bits, 1-2 channels, 16000/24000/48000 Hz), one `data` chunk,
  little-endian only (Section 3.1). Everything else — IEEE float,
  A-law/mu-law, 24/32-bit, extensible format, non-standard or
  unknown chunks (including LIST/INFO) — is rejected with a
  structured error per the Section 3.2 table (`FormatMismatchError`
  for format problems with a `reason` field, `DataIntegrityError`
  for size/corruption problems, `BufferOverflowError` for oversize
  data). The 2^31-1 byte guard, the RIFF/data size consistency
  check, sizing buffers only after reading the data chunk size, and
  the write-side frame-length check (`PipelineError` on mismatch)
  follow Section 3.3.
- **Resample math:** Output counts and positions use the exact
  rational floor rule `floor(input * outRate / inRate)` (Section 1.2;
  the legacy ticket lists the resampler rate set as
  16k/24k/44.1k/48kHz, with the WAV subset narrower at
  16k/24k/48kHz). Internal resampler arithmetic is Float32 (no
  fixed-point path in the Pure Dart implementation; Section 1.3).
- **Streaming resampler (ADR-010):** The first adoption candidate
  is the Pure Dart polyphase/windowed-sinc resampler (Blackman
  windowed sinc by direct convolution, per-phase coefficient cache,
  streaming with flush; Section 1.1). The kernel is centered
  (zero-phase), so timestamp shift is 0 and
  `TimeMap.resamplerDelaySamples` is 0, applied once in the DSP
  stage and never re-subtracted entry-relatively; the buffering
  lookahead is exposed as `latencyInputSamples` (Section 1.4).
  Quality profiles are Fast (ZC8), Speech (ZC16), Balanced (ZC32,
  default), and HighQuality (ZC64); no speedup sacrifices numeric
  accuracy, and agreement with the reference behaviour is fixed by
  tests (Section 1.1). SpeexDSP (and libsamplerate / OS APIs) stay
  benchmark comparison targets only, with no FFI product dependency
  (Section 1.1, ADR-010).
- **Frequency-response verification:** Anti-alias verification uses
  the synthetic fixtures of Section 6 (single-frequency sweep,
  white noise via RMS comparison in P0, impulse response), with
  expectation values derived from theory and a 1e-6 float tolerance
  (Sections 6.1, 6.2). The gate values are the ADR-010 G1/G2 values
  quoted in the legacy ticket (passband at or below 0.9×Nyquist,
  stopband at or above 1.125×Nyquist); `docs/design/lane-gates.md`
  and ADR-010 record G1-G4/G6 (and G7) as host-measured PASS for the
  gate profiles, with G5 (device) NOT_RUN.
- **Execution and ownership boundaries:** DSP runs after ring-buffer
  dequeue, not on the strict realtime callback path, where only
  native-memory writes, bounded ring-buffer enqueue, and overrun
  counter increments are allowed (Sections 7.1, 7.2; Core contract
  Section 4.2). Within the DSP chain, borrowed views stay in
  callback scope, owned copies cross Isolate boundaries, gain is
  in-place, and buffer copy counts are measured with an ideal-chain
  target of at most 3 copies (Sections 8.1-8.3). `TransferableTypedData`
  transfer is the recommended policy, with the SendPort comparison
  still [UNKNOWN] (DSP-UKN-04, Section 7.3). These are recorded
  here as design principles with their original modality
  (recommended/target), not strengthened into new SHALLs beyond the
  Core realtime prohibitions.
- **Dependencies and public API:** The package manifest depends only
  on `schnee_audio_core` (path) plus dev dependencies (test/lints);
  the public API exposes only Core/Dart types (legacy acceptance
  mapping).

## Risks / Trade-offs

- [UNKNOWN] items retained (Section 10): DSP-UKN-01 (Pure Dart
  resampler device RTF/memory, ADR-010 G5, NOT_RUN), DSP-UKN-02
  (resample quality parameter optimum), DSP-UKN-03 (fixed-point
  precision/performance), DSP-UKN-04 (`TransferableTypedData` vs
  SendPort performance; Core UKN-03), DSP-UKN-05 (device DSP-chain
  RTF against the provisional NFR-03 criterion ≤0.1), DSP-UKN-06
  (KissFFT merge-permission holder beyond mborgerding; P1),
  DSP-UKN-07 (3+ channel handling; P0 is 1-2 channels only),
  DSP-UKN-08 (anti-alias suppression target, -60 dB etc., to
  calibrate in PoC), DSP-UKN-09 (WAV metadata chunks on write;
  excluded by the P0 minimum subset), and DSP-UKN-10 (strict
  realtime static-analysis rules; Core UKN-01). The delta spec does
  not resolve these.
- ADR-010 G5 is NOT_RUN: formal adoption of the Pure Dart resampler
  is undetermined until device RTF/memory is measured, so this
  change remains active and must not be archived, and no device
  performance is claimed (`docs/design/lane-gates.md` Lane 2 rows).
- Retained source discrepancy: the legacy ticket's New Files table
  describes `resampler_math.dart` as 16k/24k/48kHz only and
  `dsp-pipeline.md` Section 1.2 lists six 16k/24k/48kHz ratios with a
  constraint sentence excluding 44100→16000, while the legacy
  Summary and acceptance mapping (and ADR-010) include 44.1kHz in
  the resampler set. The delta spec follows the legacy
  Summary/acceptance mapping for the resampler set
  (16k/24k/44.1k/48kHz) and keeps the WAV subset at 16k/24k/48kHz;
  the Section 1.2 constraint sentence is recorded here as an
  unreconciled discrepancy, not silently rewritten.
- Retained source discrepancy: the legacy ticket lists 54 tests in
  its New Files table and 108 tests in its Verification Commands
  ("at time of writing"). Both figures are quoted as of the legacy
  ticket; neither is asserted here as the current count.
- Frequency-response scope: the legacy acceptance row states the
  passband/stopband values without a profile qualifier, while
  ADR-010 G1/G2 qualify the guarantee by profile (Balanced ZC32 and
  above meet G1/G2; Fast ZC8 does not meet G1, and Fast/Speech do
  not meet G2) and Section 6.1 states the values for the default
  ZC32 profile. The delta spec follows the ADR-010/default-profile
  qualification.
- The delta spec is a thin restatement: exhaustive tables (the
  Section 1.2 ratio table, the Section 3.2 error table) remain in
  `docs/design/dsp-pipeline.md`, so the two documents must be read
  together; section references in the delta preserve that
  traceability.
