/// Encoded-storage boundary contract (Opus/FLAC).
///
/// Encoded formats live ONLY at the storage boundary: capture and
/// analysis always work on decoded PCM in the original-audio clock.
/// This file defines the delay accounting that must accompany any
/// encoded stream so decoded samples can be placed back onto the
/// original clock through TimeMap:
///
/// - Opus: granule positions count decoded samples INCLUDING
///   priming. Source-clock position of a decoded sample is
///   `(granulePosition48k - preSkip48k)` rescaled from the 48 kHz
///   Opus clock to the source rate by the fixed rational rule in
///   [opusSamples48kToSource]. `lookahead` (OPUS_GET_LOOKAHEAD) is
///   encoder latency: it affects live-capture timestamp alignment,
///   is implementation/version dependent, and must be recorded from
///   the encoder at encode time — never hardcoded here.
/// - FLAC: lossless; priming is 0 by definition (same-sample
///   positions after decode).
///
/// Conversion 48k -> source uses exact rational arithmetic with
/// round-half-up for non-negative counts (half-away-from-zero when
/// applied symmetrically to negative priming offsets), matching
/// the resampler convention of fixing rounding rules. Source rates
/// are capped at 384 kHz and results beyond 2^62 samples are
/// rejected instead of wrapping.
library;

/// Codec identifier for stored audio.
enum EncodedCodec { opus, flac }

/// Delay/layout metadata that must travel with an encoded stream.
class EncodedStreamLayout {
  final EncodedCodec codec;

  /// OpusHead pre-skip in 48 kHz samples (0 for FLAC).
  final int preSkipSamples48k;

  /// End-trim samples at stream end in 48 kHz units (0 for FLAC).
  final int endTrimSamples48k;

  /// Encoder lookahead in 48 kHz samples as reported by
  /// OPUS_GET_LOOKAHEAD at encode time (0 for FLAC; informational
  /// for live alignment, not subtracted from granule positions).
  final int encoderDelaySamples48k;

  const EncodedStreamLayout({
    required this.codec,
    this.preSkipSamples48k = 0,
    this.endTrimSamples48k = 0,
    this.encoderDelaySamples48k = 0,
  });

  /// FLAC is lossless with identical sample positions.
  const EncodedStreamLayout.flac()
      : codec = EncodedCodec.flac,
        preSkipSamples48k = 0,
        endTrimSamples48k = 0,
        encoderDelaySamples48k = 0;

  void validate() {
    if (preSkipSamples48k < 0 ||
        endTrimSamples48k < 0 ||
        encoderDelaySamples48k < 0) {
      throw ArgumentError('layout counts must be >= 0');
    }
    if (preSkipSamples48k > (1 << 62) ||
        endTrimSamples48k > (1 << 62) ||
        encoderDelaySamples48k > (1 << 62)) {
      throw ArgumentError('layout counts must be <= 2^62');
    }
    if (codec == EncodedCodec.opus && preSkipSamples48k > 65535) {
      // OpusHead pre-skip is a 16-bit field (RFC 7845).
      throw ArgumentError.value(preSkipSamples48k, 'preSkipSamples48k',
          'Opus pre-skip must fit 16 bits (<= 65535)');
    }
    if (codec == EncodedCodec.flac &&
        (preSkipSamples48k != 0 ||
            endTrimSamples48k != 0 ||
            encoderDelaySamples48k != 0)) {
      throw ArgumentError('FLAC layout must have zero priming/delay');
    }
  }
}

/// Converts a non-negative count of 48 kHz Opus-clock samples to the
/// source clock by exact rational scaling with round-half-up:
/// `floor((n * sourceRate + 24000) / 48000)`.
/// (48000 = 2 * 24000; adding half the denominator before integer
/// division implements round-half-up for non-negative n.)
int opusSamples48kToSource(int samples48k, int sourceRate) {
  if (samples48k < 0) {
    throw ArgumentError.value(samples48k, 'samples48k', 'must be >= 0');
  }
  if (sourceRate <= 0 || sourceRate > 384000) {
    throw ArgumentError.value(
        sourceRate, 'sourceRate', 'must be in (0, 384000]');
  }
  // Overflow-safe: split into quotient/remainder on 48000 first.
  final q = samples48k ~/ 48000;
  if (q > (1 << 62) ~/ sourceRate) {
    throw ArgumentError.value(
        samples48k, 'samples48k', 'result would exceed 2^62 samples');
  }
  final r = samples48k % 48000;
  final result = q * sourceRate + (r * sourceRate + 24000) ~/ 48000;
  if (result < 0 || result > (1 << 62)) {
    throw ArgumentError.value(
        samples48k, 'samples48k', 'converted result exceeds 2^62');
  }
  return result;
}

/// FLAC decoded position is the identity (lossless, zero priming):
/// the input position is already in the source clock. Requires a
/// FLAC layout so an Opus stream can never be silently treated as
/// identity-mapped.
int flacDecodedPosition(EncodedStreamLayout layout, int sourcePosition) {
  layout.validate();
  if (layout.codec != EncodedCodec.flac) {
    throw ArgumentError('flacDecodedPosition requires a FLAC layout');
  }
  if (sourcePosition < 0) {
    throw ArgumentError.value(sourcePosition, 'sourcePosition', 'must be >= 0');
  }
  return sourcePosition;
}

/// Source-clock position of a decoded sample at Opus granule
/// position [granulePosition48k] under [layout].
/// Result may be negative for priming samples before position 0.
int opusDecodedPosition(
  EncodedStreamLayout layout,
  int granulePosition48k,
  int sourceRate,
) {
  layout.validate();
  if (layout.codec != EncodedCodec.opus) {
    throw ArgumentError('opusDecodedPosition requires an Opus layout; '
        'use flacDecodedPosition for FLAC');
  }
  if (sourceRate <= 0 || sourceRate > 384000) {
    throw ArgumentError.value(
        sourceRate, 'sourceRate', 'must be in (0, 384000]');
  }
  // Overflow-safe sign handling: compare before subtracting so
  // extreme granule values cannot wrap int64 and flip sign.
  if (granulePosition48k >= layout.preSkipSamples48k) {
    return opusSamples48kToSource(
        granulePosition48k - layout.preSkipSamples48k, sourceRate);
  }
  if (granulePosition48k < -(1 << 62)) {
    throw ArgumentError.value(granulePosition48k, 'granulePosition48k',
        'outside supported range [-(2^62), 2^63)');
  }
  // Priming region before source position 0: symmetric magnitude.
  return -opusSamples48kToSource(
      layout.preSkipSamples48k - granulePosition48k, sourceRate);
}
