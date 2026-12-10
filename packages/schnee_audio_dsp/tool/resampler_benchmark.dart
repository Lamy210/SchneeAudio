/// Resampler benchmark: RTF (real-time factor) and RSS per rate pair.
///
/// Usage:
///   dart run tool/resampler_benchmark.dart            (JIT)
///   dart compile exe tool/resampler_benchmark.dart -o /tmp/bench
///   /tmp/bench                                        (AOT)
///
/// Each measurement: deterministic 3 s signal, 1 warmup + 5 timed
/// iterations (median reported). RTF = elapsed / 3 s audio.
/// RSS is ProcessInfo.currentRss sampled after the run (indicative;
/// device memory measurement remains NOT_RUN). Host numbers only —
/// NOT evidence for the ADR-010 G5 device gate.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

Float32List signal(int rate) {
  final n = rate * 3;
  return Float32List.fromList([
    for (var i = 0; i < n; i++)
      0.6 * math.sin(2 * math.pi * 440 * i / rate) +
          0.3 * math.sin(2 * math.pi * 1234 * i / rate) +
          0.1 * math.sin(2 * math.pi * 5000 * i / rate),
  ]);
}

({int medianMs, int rssAfter}) measure(void Function() body) {
  body(); // warmup
  final samples = <int>[];
  for (var i = 0; i < 5; i++) {
    final sw = Stopwatch()..start();
    body();
    sw.stop();
    samples.add(sw.elapsedMicroseconds);
  }
  samples.sort();
  return (
    medianMs: samples[2] ~/ 1000,
    rssAfter: ProcessInfo.currentRss,
  );
}

void main() {
  const rates = [16000, 24000, 44100, 48000];
  for (final inRate in rates) {
    final input = signal(inRate);
    for (final outRate in rates) {
      final offline =
          measure(() => resampleFloat32WindowedSinc(input, inRate, outRate));
      final streaming = measure(() {
        final s = PolyphaseResamplerStream(inRate: inRate, outRate: outRate);
        for (var p = 0; p < input.length; p += 1024) {
          final end = math.min(input.length, p + 1024);
          s.process(Float32List.sublistView(input, p, end));
        }
        s.flush();
      });
      print(jsonEncode({
        'inRate': inRate,
        'outRate': outRate,
        'offlineMs': offline.medianMs,
        'offlineRtf': offline.medianMs / 3000,
        'streamMs': streaming.medianMs,
        'streamRtf': streaming.medianMs / 3000,
        'rssBytes': offline.rssAfter,
      }));
    }
  }
}
