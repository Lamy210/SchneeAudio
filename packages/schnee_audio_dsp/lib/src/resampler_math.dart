/// Exact rational sample-rate conversion math.
///
/// Rules (docs/design/dsp-pipeline.md Section 1.2 and
/// core-contracts.md Section 3.2):
/// - Resampling supports 16000 / 24000 / 44100 / 48000 Hz in P0
///   (44100 included for media-file interchange rates; its ratios
///   against the others are exact rationals: 44100<->48000 = 147:160,
///   44100<->24000 = 147:80, 44100<->16000 = 441:160). Any other rate
///   is rejected with [FormatMismatchError].
/// - The PCM16 WAV subset is unchanged and narrower:
///   16000 / 24000 / 48000 Hz only (see [supportedWavSampleRates]).
/// - Output sample count is `floor(inputSamples * outRate / inRate)`.
/// - Positions convert with the same floor rule.
///
/// The anti-aliased resampler itself is the Pure Dart streaming
/// windowed-sinc implementation (windowed_sinc_resampler.dart), the
/// first adoption candidate under the formal gate in
/// docs/design/lane-gates.md. SpeexDSP is retained only as a
/// benchmark comparison target (not a product dependency).
library;

import 'package:schnee_audio_core/schnee_audio_core.dart';

/// Sample rates supported by the resampler in P0.
const List<int> supportedResampleRates = [16000, 24000, 44100, 48000];

bool isSupportedResampleRate(int rate) => supportedResampleRates.contains(rate);

/// Sample rates accepted by the PCM16 WAV subset (narrower than the
/// resampler set; 44100 Hz WAV is rejected at the WAV layer).
const List<int> supportedWavSampleRates = [16000, 24000, 48000];

/// Backward-compatible alias for [supportedWavSampleRates].
const List<int> supportedSampleRates = supportedWavSampleRates;

bool isSupportedSampleRate(int rate) => supportedSampleRates.contains(rate);

void _validateRates(int inRate, int outRate) {
  if (!isSupportedResampleRate(inRate) || !isSupportedResampleRate(outRate)) {
    throw FormatMismatchError(
      message: 'unsupported sample-rate conversion $inRate -> $outRate Hz; '
          'P0 supports only $supportedResampleRates',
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
