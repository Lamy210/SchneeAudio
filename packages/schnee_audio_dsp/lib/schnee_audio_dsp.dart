/// SchneeAudio DSP - PCM conversion, gain/level analysis, PCM16 WAV I/O,
/// Pure Dart streaming resampler, and log-mel features.
///
/// The resampler is the first adoption candidate (ADR-010); its
/// formal adoption gate includes on-device performance (NOT_RUN).
/// SpeexDSP is retained only as a benchmark comparison target and
/// is not a product dependency. Platform note: sample-count
/// arithmetic uses Dart native 64-bit integers; the package targets
/// Dart VM/AOT (mobile), not web's 53-bit number range.
library;

export 'src/encoded_audio.dart';
export 'src/levels.dart';
export 'src/mel_features.dart';
export 'src/pcm_conversion.dart';
export 'src/windowed_sinc_resampler.dart';
export 'src/processors.dart';
export 'src/resampler_math.dart';
export 'src/wav.dart';
