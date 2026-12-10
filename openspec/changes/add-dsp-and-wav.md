# OpenSpec Change: add-dsp-and-wav

- ID: add-dsp-and-wav
- Lane: 2 (DSP)
- Status: proposed — Pure Dart implemented (incl. streaming resampler); formal adoption gate = ADR-010 device performance (NOT_RUN)
- Depends on: define-audio-core-contracts (implemented)
- Affected packages: `packages/schnee_audio_dsp`

## Summary

Pure Dart DSP utilities that require no third-party dependency:
PCM sample-format conversion, stereo downmix, gain with clipping
diagnostics, peak/RMS/dBFS measurement, PCM16 WAV subset I/O, the
exact rational resample-count math (16k/24k/44.1k/48kHz), and the
streaming Pure Dart polyphase resampler (first adoption candidate
per ADR-010). SpeexDSP is excluded from product candidates and
retained only as a benchmark comparison target; the formal gate is
now Pure Dart quality (host-measured) plus device performance
(NOT_RUN).

## Changes

### New Files

| File | Description |
|---|---|
| `packages/schnee_audio_dsp/pubspec.yaml` | Package manifest; depends only on `schnee_audio_core` (path). |
| `packages/schnee_audio_dsp/lib/src/pcm_conversion.dart` | Int16/Int24/Float32 conversion (saturation, NaN/Inf rejection), frame-level `convertSampleFormat`, `downmixToMono`. |
| `packages/schnee_audio_dsp/lib/src/levels.dart` | `applyGain` with `ClippingInfo`, `measureLevels`, `measureChannelPeaks`, -200 dBFS floor. |
| `packages/schnee_audio_dsp/lib/src/wav.dart` | PCM16 WAV subset encode/decode with the Section 3.2 structured-error table and 2^31-1 overflow guard. |
| `packages/schnee_audio_dsp/lib/src/resampler_math.dart` | `floor(input * outRate / inRate)` counts/positions for 16k/24k/48k only. |
| `packages/schnee_audio_dsp/test/` | Conversion, levels, WAV, and resampler-math tests (54 tests). |

## Acceptance Criteria Mapping

| Criterion | Evidence |
|---|---|
| DSP-01 format conversion saturates and rejects NaN/Inf | pcm_conversion_test.dart (asymmetric +32767/-32768, Int24 extremes) |
| DSP-01 downmix stereo->mono in float space | downmixToMono tests |
| DSP-02 WAV PCM16 subset only; corrupt input rejected structurally | wav_test.dart Section 3.2 table cases |
| Resample counts follow the fixed floor rule (incl. 44.1kHz) | resampler_math_test.dart, resampler_streaming_test.dart |
| Streaming resampler: chunked == offline, flush count exact, bounded history | resampler_streaming_test.dart |
| Frequency response: passband >=0.98 (<=0.9xNyq), stopband <=-50dB (>=1.125xNyq) | windowed_sinc_resampler_test.dart, tool/resampler_sweep.dart |
| Gain clipping is reported, never silent | levels_test.dart ClippingInfo cases |
| No third-party types in public API | public API uses only core/Dart types; pubspec deps = core + dev(test/lints) |

## Non-Goals

- Native resamplers as product dependencies (SpeexDSP excluded per ADR-010; reconsider only if the Pure Dart device-performance gate fails).
- FFT/STFT (P1), Opus/FLAC (P1), WebRTC AEC/AGC/NS (P1).
- Any network access.

## Verification Commands

```bash
cd packages/schnee_audio_dsp
dart pub get
dart analyze
dart test
```

Expected result: `dart analyze` reports no issues; `dart test` passes
(104 tests at time of writing).

## Open Questions

- ADR-010 G5: Pure Dart resampler device RTF/memory ([UNKNOWN] until measured on hardware).
- 44.1kHz WAV remains outside the PCM16 subset (resampler-only rate).
- DSP-UKN-08: anti-alias suppression target (-60 dB etc.) to calibrate in PoC.
