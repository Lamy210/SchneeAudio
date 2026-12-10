# Changelog

## 0.1.0

Initial Pure Dart DSP implementation.

### Resampler default change (zero crossings 16 -> 32)

The default kernel width (`zeroCrossingsPerSide`) changed from 16 to
32 in this development cycle:

- Buffering latency grows: e.g. 48kHz -> 16kHz first-output latency
  49 -> 97 input samples. Timestamps are unaffected (zero-phase
  centered kernel); only lookahead/buffering changes.
- Compute cost roughly doubles (taps per output ~2x).
- Stopband suppression at 1.125x output Nyquist improves from
  about -39 dB to about -75 dB (48k -> 16k, host-measured).

Existing callers that need the previous cost/latency profile can
pass `ResamplerQualityProfile.speech` (ZC=16) explicitly. Passing
both `profile` and a non-default `zeroCrossingsPerSide` is now an
`ArgumentError` instead of silently preferring the profile.
