/// Local micro-benchmark for pure-Dart DSP primitives.
///
/// Usage: `dart run tool/benchmark.dart`
///
/// Prints one JSON object per measurement to stdout. This measures the
/// development host CPU only (no device, no AOT release build): results
/// are NOT evidence for NFR-03 device budgets. Real-device RTF/RSS
/// remain NOT_RUN until measured on target hardware (see
/// docs/validation/benchmark-plan.md).
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

AudioFrame syntheticInt16({
  required int seconds,
  required int sampleRate,
  required int channels,
}) {
  final count = seconds * sampleRate * channels;
  final data = Uint8List(count * 2);
  final v = ByteData.view(data.buffer);
  for (var i = 0; i < count; i++) {
    // Deterministic pseudo-signal: 440 Hz sine, amplitude 0.5 full scale.
    final t = (i ~/ channels) / sampleRate;
    final s = (0.5 * math.sin(2 * math.pi * 440 * t) * 32768).round();
    v.setInt16(i * 2, s.clamp(-32768, 32767).toInt(), Endian.little);
  }
  return AudioFrame(
    format: AudioFormat(
        sampleRate: sampleRate,
        channelCount: channels,
        sampleFormat: SampleFormat.pcmInt16,
        streamId: 'bench',
        formatRevision: 1),
    startPosition: 0,
    data: data,
    sampleCount: seconds * sampleRate,
  );
}

void measure(
    String name, int audioSamples, int sampleRate, void Function() body) {
  // Warm-up (JIT) then a single timed pass; reported as-is.
  body();
  final sw = Stopwatch()..start();
  body();
  sw.stop();
  final audioSeconds = audioSamples / sampleRate;
  print(jsonEncode({
    'name': name,
    'audioSeconds': audioSeconds,
    'elapsedMs': sw.elapsedMilliseconds,
    'rtfHostJitOnly': sw.elapsedMilliseconds / 1000 / audioSeconds,
    'note': 'host JIT, not device evidence (NOT_RUN for NFR-03)',
  }));
}

void main() {
  final mono3s = syntheticInt16(seconds: 3, sampleRate: 48000, channels: 1);
  final stereo3s = syntheticInt16(seconds: 3, sampleRate: 48000, channels: 2);

  measure('decodeToFloat32 mono 48k 3s', mono3s.sampleCount, 48000,
      () => decodeToFloat32(mono3s));
  measure('applyGain x1.25 mono 48k 3s', mono3s.sampleCount, 48000,
      () => applyGain(mono3s, 1.25));
  measure('measureLevels mono 48k 3s', mono3s.sampleCount, 48000,
      () => measureLevels(mono3s));
  measure('downmixToMono stereo 48k 3s', stereo3s.sampleCount, 48000,
      () => downmixToMono(stereo3s));
  measure('encodePcm16Wav mono 48k 3s', mono3s.sampleCount, 48000,
      () => encodePcm16Wav(mono3s));
  measure('convertSampleFormat to float32 mono 48k 3s', mono3s.sampleCount,
      48000, () => convertSampleFormat(mono3s, SampleFormat.pcmFloat32));
}
