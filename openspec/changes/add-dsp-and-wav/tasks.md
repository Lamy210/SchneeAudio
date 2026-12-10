# Tasks

## 1. Package and Pure Dart utilities

- [x] 1.1 Add `packages/schnee_audio_dsp/pubspec.yaml` depending only on `schnee_audio_core` (path), plus dev dependencies (test/lints)
- [x] 1.2 Add `packages/schnee_audio_dsp/lib/src/pcm_conversion.dart` with Int16/Int24/Float32 conversion (saturation, NaN/Inf rejection), frame-level `convertSampleFormat`, and `downmixToMono`
- [x] 1.3 Add `packages/schnee_audio_dsp/lib/src/levels.dart` with `applyGain` and `ClippingInfo`, `measureLevels`, `measureChannelPeaks`, and the -200 dBFS floor
- [x] 1.4 Add `packages/schnee_audio_dsp/lib/src/wav.dart` with PCM16 WAV subset encode/decode, the Section 3.2 structured-error table, and the 2^31-1 overflow guard
- [x] 1.5 Add `packages/schnee_audio_dsp/lib/src/resampler_math.dart` with the `floor(input * outRate / inRate)` counts/positions for 16k/24k/44.1k/48kHz (resampler set; WAV subset 16k/24k/48kHz)
- [x] 1.6 Add `packages/schnee_audio_dsp/lib/src/windowed_sinc_resampler.dart`: the streaming Pure Dart polyphase resampler (first adoption candidate per ADR-010; chunked == offline, exact flush count, bounded history), with SpeexDSP excluded from product candidates

## 2. Tests and verification

- [x] 2.1 Add conversion, levels, WAV, and resampler-math tests under `packages/schnee_audio_dsp/test/` covering the legacy acceptance criteria mapping (DSP-01 saturation/asymmetric extremes and NaN/Inf rejection, downmix in float space, DSP-02 Section 3.2 WAV table cases, floor-rule counts including 44.1kHz, `ClippingInfo` cases)
- [x] 2.2 Add streaming-resampler and windowed-sinc tests (chunked == offline, flush count exact, bounded history; passband/stopband frequency-response values) with host evidence via `tool/resampler_sweep.dart`
- [x] 2.3 Run `dart pub get`, `dart analyze` (no issues), and `dart test` in `packages/schnee_audio_dsp` per the legacy verification commands (108 tests at time of writing per the legacy ticket, whose New Files table lists 54 tests; neither figure is asserted as the current count)

## 3. Formal adoption gate (open)

- [ ] 3.1 ADR-010 G5: measure the Pure Dart resampler on device (RTF/memory) — NOT_RUN, [UNKNOWN] until measured on hardware (DSP-UKN-01); this change remains active and is not archived until the gate passes
- [ ] 3.2 DSP-UKN-08: calibrate the anti-alias suppression target (-60 dB etc.) in PoC — [UNKNOWN]
