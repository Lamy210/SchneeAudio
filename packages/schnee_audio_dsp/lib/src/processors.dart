/// [AudioProcessor] adapters over the synchronous DSP utilities.
///
/// Cancellation contract (core-contracts.md Section 6.1): processors
/// check the [CancellationToken] before processing each frame; a frame
/// already being processed is an atomic operation and is not
/// interrupted mid-way. After [dispose], any use throws [StateError].
/// These adapters must never be called from a strict realtime callback.
library;

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'levels.dart';
import 'pcm_conversion.dart';

abstract class _BaseProcessor implements AudioProcessor {
  bool _disposed = false;

  void checkUsable() {
    if (_disposed) {
      throw StateError('$runtimeType has been disposed');
    }
  }

  @override
  Future<void> flush() async {
    checkUsable();
  }

  @override
  Future<void> reset() async {
    checkUsable();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
  }
}

/// Applies a fixed linear gain (see [applyGain] for clipping rules).
/// Output format equals input format (same instance, same revision).
class GainProcessor extends _BaseProcessor {
  final double gainLinear;

  GainProcessor(this.gainLinear) {
    if (gainLinear.isNaN || gainLinear.isInfinite) {
      throw ArgumentError.value(
          gainLinear, 'gainLinear', 'gain must be finite');
    }
  }

  @override
  AudioFormat? get requiredInputFormat => null;

  @override
  AudioFormat? get outputFormat => null;

  @override
  Future<AudioFrame> process(AudioFrame input, CancellationToken token) async {
    checkUsable();
    token.throwIfCancelled();
    return applyGain(input, gainLinear).frame;
  }
}

/// Converts samples to a fixed target [SampleFormat]
/// (see [convertSampleFormat] for saturation/NaN rules).
class SampleFormatConversionProcessor extends _BaseProcessor {
  final SampleFormat target;

  SampleFormatConversionProcessor(this.target);

  @override
  AudioFormat? get requiredInputFormat => null;

  // The output format depends on the input's rate/channels/stream, so
  // no single AudioFormat can be declared ahead of time (null here
  // means "derived from input with sampleFormat replaced by target";
  // formatRevision is incremented by convertSampleFormat itself).
  @override
  AudioFormat? get outputFormat => null;

  @override
  Future<AudioFrame> process(AudioFrame input, CancellationToken token) async {
    checkUsable();
    token.throwIfCancelled();
    return convertSampleFormat(input, target);
  }
}

/// Stereo -> mono downmix (see [downmixToMono]).
class DownmixProcessor extends _BaseProcessor {
  DownmixProcessor();

  @override
  AudioFormat? get requiredInputFormat => null;

  @override
  AudioFormat? get outputFormat => null;

  @override
  Future<AudioFrame> process(AudioFrame input, CancellationToken token) async {
    checkUsable();
    token.throwIfCancelled();
    return downmixToMono(input);
  }
}
