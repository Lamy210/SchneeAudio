# Spec Delta

## Purpose

This capability defines the Pure Dart DSP utilities for
`schnee_audio_dsp`: PCM sample-format conversion and stereo
downmix, gain with clipping diagnostics, peak/RMS/dBFS measurement,
PCM16 WAV subset I/O with structured errors, the exact rational
resample-count math, and the streaming Pure Dart polyphase
resampler (first adoption candidate per ADR-010, formal adoption
gate NOT_RUN on device).

## ADDED Requirements

### Requirement: PCM Sample-Format Conversion (DSP-01)

`SampleFormat` conversion SHALL cover `pcmInt16`, `pcmInt24`, and
`pcmFloat32` with saturation and NaN/Inf rejection
(`docs/design/dsp-pipeline.md` Section 2.1). Float32/integer
conversion SHALL use normalized float space with asymmetric Int16
saturation (+32767/-32768, matching WAV PCM16); Int16/Int24
conversion SHALL be direct 8-bit shifts without a Float32
round-trip.

#### Scenario: Float32 to Int16 saturates asymmetrically

- **WHEN** Float32 values at or beyond +1.0 and -1.0 are converted to Int16
- **THEN** they saturate to +32767 and -32768 respectively, via clamp then scaling (non-negative by 32767, negative by 32768)

#### Scenario: NaN and Infinity are rejected

- **WHEN** a Float32 sample is NaN or Infinity
- **THEN** conversion is rejected with `FormatMismatchError` and no implicit zero replacement occurs

#### Scenario: Int16 and Int24 normalized scales and extremes

- **WHEN** Int16 is converted to Float32, or Int24 extremes are converted to and from Float32
- **THEN** Int16 divides by 32768.0 and Int24 uses 3-byte little-endian sign extension over 8388608.0, with the same saturation and NaN/Inf validation

#### Scenario: Int16 and Int24 convert directly

- **WHEN** audio is converted between Int16 and Int24
- **THEN** an 8-bit shift is applied directly (left to Int24, right to Int16), truncating rather than rounding on narrowing

### Requirement: Stereo Downmix to Mono (DSP-01)

Downmix SHALL support only stereo (2ch) to mono (1ch) in P0,
computed in float space as `mono[n] = (left[n] + right[n]) / 2.0`,
with saturation applied when converting back to an integer format
(`docs/design/dsp-pipeline.md` Section 2.2). Channel upmix (mono to
stereo) SHALL NOT be performed. Inputs with 3 or more channels, or
an LFE channel, SHALL be rejected with `FormatMismatchError`.

#### Scenario: Stereo downmix averages in float space

- **WHEN** stereo samples are downmixed to mono
- **THEN** each mono sample is the float-space average `(left + right) / 2.0` of the stereo pair

#### Scenario: Unsupported channel counts are rejected

- **WHEN** an input with 3 or more channels or an LFE channel is presented for downmix
- **THEN** it is rejected with `FormatMismatchError`

### Requirement: Conversion Frame Format Contract

Every conversion result SHALL carry a new `AudioFormat` instance;
when `sampleRate`, `channelCount`, or `sampleFormat` changes,
`formatRevision` SHALL be incremented relative to the input
(`docs/design/dsp-pipeline.md` Section 2.3). The `streamId` SHALL be
preserved for the same stream, and a changed `startPosition` SHALL
be recomputed in the output clock and recorded via `TimeMap`.

#### Scenario: Format change increments the revision

- **WHEN** a conversion changes the sample format or channel count
- **THEN** the output frame carries a new `AudioFormat` with `formatRevision` incremented and the same `streamId` for the same stream

#### Scenario: Sample format conversion preserves the clock

- **WHEN** only the sample format changes at an unchanged sample rate
- **THEN** `startPosition` is preserved in the unchanged clock

### Requirement: Gain and Clipping Diagnostics

`applyGain` SHALL apply a linear gain (from dB via `10^(dB/20)`),
saturate the result to normalized [-1.0, 1.0], and report every
clipped sample in a `ClippingInfo` diagnostic (clipped sample
count, maximum excess, first clipping position) — clipping SHALL
never be silent (`docs/design/dsp-pipeline.md` Sections 4.1, 4.3).

#### Scenario: Gain clipping is reported, never silent

- **WHEN** gain pushes samples beyond [-1.0, 1.0]
- **THEN** the output saturates and `ClippingInfo` reports the clipped sample count, maximum excess, and first clipping position

#### Scenario: No clipping reports an empty diagnostic

- **WHEN** gain is applied with no sample exceeding [-1.0, 1.0]
- **THEN** `ClippingInfo` reports no clipping

### Requirement: Peak/RMS/dBFS Measurement

Peak/RMS/dBFS measurement SHALL run in normalized Float32 space
[-1.0, 1.0] (integer input decoded first) with no window function
in P0 (Sections 4.1, 4.2). Peak SHALL be the maximum absolute value
overall and per channel; RMS SHALL be `sqrt(sum(sample^2) / N)` over
all channel samples; dBFS SHALL be `20 * log10(value)` floored at
-200.0 for zero/silence. NaN/Infinity input SHALL be rejected with
`FormatMismatchError`.

#### Scenario: Silence uses the -200 dBFS floor

- **WHEN** peak or RMS is zero
- **THEN** the dBFS value is -200.0 rather than -infinity

#### Scenario: Non-finite samples are rejected before measurement

- **WHEN** level measurement sees a NaN or Infinity Float32 sample
- **THEN** it is rejected with `FormatMismatchError`

#### Scenario: Overall and per-channel peaks are measured

- **WHEN** levels are measured on a multi-channel frame
- **THEN** both the overall peak/RMS/dBFS and the per-channel peaks are reported, with RMS over all channel samples and no window function

### Requirement: PCM16 WAV Subset Definition (DSP-02)

WAV I/O SHALL accept only the P0 minimum PCM16 subset: `RIFF` /
`WAVE`, one 16-byte `fmt ` chunk (PCM format 1, 16 bits, 1-2
channels, 16000/24000/48000 Hz), one `data` chunk, little-endian
only (Section 3.1). Every other layout — including 44.1kHz WAV,
IEEE float, A-law/mu-law, 24/32-bit, extensible format, and unknown
chunks — SHALL be rejected, never implicitly converted.

#### Scenario: Valid PCM16 WAV subset input is accepted

- **WHEN** a PCM16 WAV with one 16-byte fmt chunk, 1-2 channels at 16000/24000/48000 Hz, and a consistent data chunk is decoded
- **THEN** its PCM16 samples are returned in the original clock

#### Scenario: Unknown chunks are rejected

- **WHEN** a WAV file contains a non-standard or unknown chunk such as LIST or INFO
- **THEN** it is rejected with `FormatMismatchError` (`reason: "unknown_chunk"`) under the minimum-subset policy

#### Scenario: 44.1kHz WAV is outside the subset

- **WHEN** a 44100 Hz WAV file is presented
- **THEN** it is rejected as an unsupported sample rate for WAV, even though 44.1kHz is a resampler rate

### Requirement: WAV Structured Errors and Size Guards

Rejection SHALL follow the Section 3.2 table: format problems
(signature, codec, bit depth, sample rate, channels, unknown chunk)
raise `FormatMismatchError` with `reason`; size/corruption problems
(file <44 bytes, odd data size, size mismatch) raise
`DataIntegrityError`; data past the 2^31-1 guard raises
`BufferOverflowError`. Buffers SHALL be sized only after reading
the data chunk size, and write SHALL verify frame length
(`PipelineError` on mismatch) (Sections 3.2, 3.3).

#### Scenario: Corrupt or non-WAV input is rejected structurally

- **WHEN** the RIFF/WAVE signature mismatches or the file is smaller than 44 bytes
- **THEN** input is rejected with `FormatMismatchError` (`reason: "not_a_wav_file"`) or `DataIntegrityError` (`reason: "file_too_small"`) respectively

#### Scenario: Unsupported WAV format fields are rejected

- **WHEN** AudioFormat is not PCM, bits per sample is not 16, the sample rate is not 16000/24000/48000 Hz, or channels are not 1 or 2
- **THEN** input is rejected with `FormatMismatchError` carrying the corresponding unsupported-codec, unsupported-bit-depth, unsupported-sample-rate, or unsupported-channels reason

#### Scenario: Size inconsistencies and oversize data are rejected

- **WHEN** the data size is odd, the declared size mismatches the actual size, or the data exceeds the 2^31-1 byte guard
- **THEN** it is rejected with `DataIntegrityError` or, for oversize data, `BufferOverflowError`, before any buffer is sized from the header alone

### Requirement: Resample Count and Position Math

Counts and positions SHALL use exact rational arithmetic with the
floor rule `floor(input * outRate / inRate)` (Section 1.2).
Resampler rates SHALL be 16000/24000/44100/48000 Hz; any other rate
conversion SHALL be rejected with `FormatMismatchError`. The
zero-phase kernel SHALL have timestamp shift 0
(`resamplerDelaySamples` = 0, applied once in the DSP stage), with
lookahead exposed as `latencyInputSamples` (Section 1.4).

#### Scenario: Output count follows the floor rule including 44.1kHz

- **WHEN** a stream of N input samples is resampled between rates in the set, including a 44100 Hz conversion
- **THEN** the total output count is exactly `floor(N * outRate / inRate)`

#### Scenario: Positions convert with the same floor rule

- **WHEN** a sample position is converted between clocks in the resampler set
- **THEN** the converted position is `floor(position * outRate / inRate)` in exact integer arithmetic

#### Scenario: Unsupported rate conversion is rejected

- **WHEN** a conversion outside 16000/24000/44100/48000 Hz is requested
- **THEN** it is rejected with `FormatMismatchError`

#### Scenario: Zero-phase delay is recorded once

- **WHEN** the Pure Dart resampler output is placed on the source clock via `TimeMap`
- **THEN** `resamplerDelaySamples` is 0, the buffering lookahead is `latencyInputSamples`, and no second delay subtraction occurs during restoration

### Requirement: Streaming Pure Dart Resampler (ADR-010)

The streaming resampler SHALL be the Pure Dart polyphase
windowed-sinc (Blackman window, per-phase coefficient cache)
resampler, first adoption candidate per ADR-010 (Section 1.1).
Chunked output SHALL equal offline output, `flush()` SHALL emit
exactly `floor(totalInput * outRate / inRate)` samples in total,
and retained history SHALL stay bounded. Profiles Fast, Speech,
Balanced (ZC32, default), and HighQuality SHALL be selectable
without sacrificing numeric accuracy for speed.

#### Scenario: Chunked streaming equals offline output

- **WHEN** the same input is processed in chunks through the streaming resampler and in one offline call
- **THEN** the two outputs are identical

#### Scenario: Flush count is exact and history stays bounded

- **WHEN** a long stream is processed in chunks and then flushed
- **THEN** the total output count equals `floor(totalInput * outRate / inRate)` and retained history does not grow with stream length

### Requirement: Resampler Frequency Response (ADR-010 G1/G2/G7)

For kernel-width-or-longer inputs at Balanced (ZC32, default) and
above, host-measured response SHALL meet ADR-010 G1/G2: passband
≥0.98 at ≤0.9×Nyquist, stopband ≤-50dB at ≥1.125×Nyquist. For
inputs shorter than the kernel width, finiteness and the exact
output-count rule SHALL still hold, without the G1/G2 quality
guarantee (G7).

#### Scenario: Frequency response meets the gate values on host

- **WHEN** the default Balanced-profile resampler is measured on host with the sweep fixtures
- **THEN** passband amplitude is ≥0.98 at or below 0.9×Nyquist and stopband/alias suppression is ≤-50dB at or above 1.125×Nyquist

#### Scenario: Short inputs keep finiteness and count without the quality guarantee

- **WHEN** an input shorter than the kernel width is resampled
- **THEN** outputs stay finite and the exact output-count rule holds, without claiming the G1/G2 quality guarantee

### Requirement: Resampler Adoption Gate (ADR-010 G5)

SpeexDSP SHALL be benchmark-only, never a product candidate; a
native resampler is reconsidered only if the Pure Dart device gate
fails. Formal adoption and device RTF/memory performance SHALL NOT
be claimed until ADR-010 G5 is measured on hardware ([UNKNOWN]
DSP-UKN-01, NOT_RUN); until then the resampler remains the first
adoption candidate only.

#### Scenario: SpeexDSP stays a benchmark target only

- **WHEN** SpeexDSP is considered for the product resampler
- **THEN** it remains a benchmark comparison target only, and a native resampler is reconsidered only if the Pure Dart device gate fails

#### Scenario: Device performance remains NOT_RUN until measured

- **WHEN** ADR-010 G5 device RTF/memory has not been measured on hardware
- **THEN** the resampler remains the first adoption candidate only, with device performance [UNKNOWN] and formal adoption undetermined

### Requirement: No Third-Party Dependencies, Types, or Network Access

The package SHALL depend only on `schnee_audio_core` (path) plus
dev dependencies (test/lints), and its public API SHALL expose
only Core/Dart types — no third-party types (legacy acceptance
mapping). The SDK SHALL perform no network access.

#### Scenario: Public API uses only Core and Dart types

- **WHEN** the `schnee_audio_dsp` public API surface is inspected
- **THEN** it contains only `schnee_audio_core` and Dart SDK types, with the manifest depending only on `schnee_audio_core` plus dev dependencies

#### Scenario: No network access in DSP processing

- **WHEN** any DSP conversion, measurement, WAV, or resample operation runs
- **THEN** no network access occurs
