/// Exact rational sample-rate conversion math.
///
/// Rules (docs/design/dsp-pipeline.md Section 1.2 and
/// core-contracts.md Section 3.2):
/// - Supported rates are exactly 16000 / 24000 / 48000 Hz in P0.
///   Any other rate is rejected with [FormatMismatchError]; arbitrary
///   rates (e.g. 44100) require a Core contract revision.
/// - Output sample count is `floor(inputSamples * outRate / inRate)`.
/// - Positions convert with the same floor rule.
///
/// This module deliberately contains no resampling DSP: the anti-aliased
/// resampler itself is SpeexDSP via FFI, which is gated on OSS hard-gate
/// primary evidence and an ARM64 build proof (DSP-UKN-01/02, [UNKNOWN]).
/// When it lands it must agree with these counts bit-for-bit.
library;

import 'package:schnee_audio_core/schnee_audio_core.dart';

/// Sample rates supported in P0 (also the WAV PCM16 subset rates).
const List<int> supportedSampleRates = [16000, 24000, 48000];

bool isSupportedSampleRate(int rate) => supportedSampleRates.contains(rate);

void _validateRates(int inRate, int outRate) {
  if (!isSupportedSampleRate(inRate) || !isSupportedSampleRate(outRate)) {
    throw FormatMismatchError(
      message: 'unsupported sample-rate conversion $inRate -> $outRate Hz; '
          'P0 supports only $supportedSampleRates',
    );
  }
}

/// `floor(inputSamples * outRate / inRate)` in exact integer arithmetic.
int resampledSampleCount(int inputSamples, int inRate, int outRate) {
  _validateRates(inRate, outRate);
  if (inputSamples < 0) {
    throw ArgumentError.value(
        inputSamples, 'inputSamples', 'must be non-negative');
  }
  if (inRate == outRate) {
    return inputSamples;
  }
  return (inputSamples * outRate) ~/ inRate;
}

/// Converts a sample position between clocks with the floor rule:
/// `floor(position * outRate / inRate)`.
int convertSamplePosition(int position, int inRate, int outRate) {
  _validateRates(inRate, outRate);
  if (position < 0) {
    throw ArgumentError.value(position, 'position', 'must be non-negative');
  }
  if (inRate == outRate) {
    return position;
  }
  return (position * outRate) ~/ inRate;
}
