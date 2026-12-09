/// SchneeAudio DSP - PCM conversion, gain/level analysis, PCM16 WAV I/O.
///
/// Pure Dart only. The high-quality resampler (SpeexDSP via FFI) is not
/// included here: it depends on the OSS hard gate and an ARM64 native
/// build proof (docs/design/dsp-pipeline.md DSP-UKN-01/02). This package
/// provides the exact rational sample-count/position math the resampler
/// and TimeMap must agree on (see `resampler_math.dart`).
///
/// Platform note: sample-count arithmetic uses Dart native 64-bit
/// integers; the package targets Dart VM/AOT (mobile), not web's
/// 53-bit number range.
library;

export 'src/levels.dart';
export 'src/mel_features.dart';
export 'src/pcm_conversion.dart';
export 'src/windowed_sinc_resampler.dart';
export 'src/processors.dart';
export 'src/resampler_math.dart';
export 'src/wav.dart';
