# Proposal

## Why

Provide the Pure Dart DSP utilities for Lane 2 (`schnee_audio_dsp`)
that require no third-party dependency: PCM sample-format conversion,
stereo downmix, gain with clipping diagnostics, peak/RMS/dBFS
measurement, PCM16 WAV subset I/O, the exact rational resample-count
math (16k/24k/44.1k/48kHz), and the streaming Pure Dart polyphase
resampler. The streaming resampler is the first adoption candidate
per ADR-010; SpeexDSP is excluded from product candidates and
retained only as a benchmark comparison target. The formal adoption
gate is Pure Dart quality (host-measured) plus device performance
(NOT_RUN), so this change remains active and is not archived.

## What Changes

- Add PCM sample-format conversion in
  `packages/schnee_audio_dsp/lib/src/pcm_conversion.dart`:
  Int16/Int24/Float32 conversion with saturation and NaN/Inf
  rejection, frame-level `convertSampleFormat`, and `downmixToMono`
  (stereo to mono in float space).
- Add gain and level measurement in
  `packages/schnee_audio_dsp/lib/src/levels.dart`: `applyGain` with
  `ClippingInfo`, `measureLevels`, `measureChannelPeaks`, and the
  -200 dBFS floor for peak/RMS/dBFS measurement.
- Add PCM16 WAV subset encode/decode in
  `packages/schnee_audio_dsp/lib/src/wav.dart`, with the structured
  error table of `docs/design/dsp-pipeline.md` Section 3.2 and the
  2^31-1 overflow guard of Section 3.3.
- Add the exact rational resample-count math in
  `packages/schnee_audio_dsp/lib/src/resampler_math.dart`:
  `floor(input * outRate / inRate)` counts and positions. The
  resampler rate set is 16k/24k/44.1k/48kHz; the PCM16 WAV subset
  remains narrower at 16k/24k/48kHz (44.1kHz WAV remains outside the
  subset and is a resampler-only rate).
- Add the streaming Pure Dart polyphase (windowed-sinc) resampler
  (`packages/schnee_audio_dsp/lib/src/windowed_sinc_resampler.dart`,
  `docs/design/dsp-pipeline.md` Section 1.1): chunked processing
  equals offline processing, the flush output count is exact, and
  the retained history is bounded. It is the first adoption
  candidate per ADR-010, pending the device-performance gate.
- Add the package manifest
  `packages/schnee_audio_dsp/pubspec.yaml` (depends only on
  `schnee_audio_core` by path, plus dev dependencies) and the
  conversion, levels, WAV, resampler-math, streaming-resampler, and
  windowed-sinc tests under `packages/schnee_audio_dsp/test/`, as
  listed in the legacy ticket's acceptance criteria mapping.

## Capabilities

### New Capabilities
- `dsp-and-wav`: Pure Dart DSP for `schnee_audio_dsp` — PCM
  sample-format conversion and stereo downmix, gain with clipping
  diagnostics, peak/RMS/dBFS measurement, PCM16 WAV subset I/O with
  structured errors, the exact rational resample-count math, and
  the streaming Pure Dart polyphase resampler, as specified in
  `docs/design/dsp-pipeline.md` and gated by ADR-010.

### Modified Capabilities
<!-- No existing capability is modified; audio-core-contracts is a dependency only. -->

## Impact

- Affected package: `packages/schnee_audio_dsp` (depends only on
  `schnee_audio_core` by path; no third-party types in the public
  API). Depends on `define-audio-core-contracts` (implemented).
- SpeexDSP is excluded from product candidates per ADR-010 and
  retained only as a benchmark comparison target; native resamplers
  are reconsidered only if the Pure Dart device-performance gate
  fails.
- Status: proposed — Pure Dart implemented (including the streaming
  resampler), but the formal adoption gate (ADR-010 device
  performance, G5) is NOT_RUN. This change therefore remains active
  in standard format and is not archived.
- Non-goals: native resamplers as product dependencies, FFT/STFT
  (P1), Opus/FLAC (P1), WebRTC AEC/AGC/NS (P1), and any network
  access. 44.1kHz WAV remains outside the PCM16 subset.
