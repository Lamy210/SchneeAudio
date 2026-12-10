/// ISOLATED PoC harness: downstream VAD impact of resampling.
///
/// Generates the same synthetic speech-like signal at 48 kHz and
/// natively at 16 kHz, resamples 48k -> 16k with each quality
/// profile, runs Silero VAD (via OrtRuntime from silero_poc.dart) on
/// both, and reports probability agreement. ASR/embedding downstream
/// effects remain NOT_RUN (no approved models); this measures the
/// VAD frontend only.
///
/// Usage:
///   ORT_DISABLE_TELEMETRY=1 dart bin/vad_harness.dart \
///     --lib <libonnxruntime.dylib> --model <silero_vad.onnx>
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

import 'package:schnee_poc_ort_silero/ort_runtime.dart';

double signalAt(double t) {
  final burst = t % 1.0;
  if (burst > 0.6) return 0.0;
  final env = math.sin(math.pi * burst / 0.6);
  var v = 0.0;
  for (var h = 1; h <= 8; h++) {
    v += (1.0 / h) * math.sin(2 * math.pi * 120 * h * t);
  }
  return 0.4 * env * v;
}

Float32List generate(int rate) => Float32List.fromList([
      for (var i = 0; i < rate * 3; i++) signalAt(i / rate),
    ]);

List<double> sileroProbs(OrtRuntime rt, Float32List samples16k) {
  var context = Float32List(64);
  var state = Float32List(256);
  final probs = <double>[];
  for (var offset = 0; offset + 512 <= samples16k.length; offset += 512) {
    final chunk = Float32List.sublistView(samples16k, offset, offset + 512);
    final input = Float32List(576)
      ..setAll(0, context)
      ..setAll(64, chunk);
    final r = rt.runChunk(input, state, 16000, (newState, newContext) {
      state = newState;
      context = newContext;
    });
    probs.add(r.prob);
  }
  return probs;
}

void main(List<String> args) {
  String arg(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final libPath = arg('--lib', '/tmp/schnee_poc/ort/libonnxruntime.dylib');
  final modelPath = arg('--model', '/tmp/schnee_poc/model/silero_vad.onnx');
  final modelBytes = File(modelPath).readAsBytesSync();

  final rt = OrtRuntime.open(libPath, modelBytes);
  try {
    final native16 = generate(16000);
    final source48 = generate(48000);
    final refProbs = sileroProbs(rt, native16);

    for (final profile in ResamplerQualityProfile.values) {
      final resampled =
          resampleFloat32WindowedSinc(source48, 48000, 16000, profile: profile);
      final probs = sileroProbs(rt, resampled);
      final n = math.min(refProbs.length, probs.length);
      var agree = 0;
      var mae = 0.0;
      for (var i = 0; i < n; i++) {
        if ((refProbs[i] >= 0.5) == (probs[i] >= 0.5)) agree++;
        mae += (refProbs[i] - probs[i]).abs();
      }
      print('{'
          '"profile":"${profile.name}",'
          '"agreement":${n == 0 ? 0 : agree / n},'
          '"mae":${n == 0 ? 0 : mae / n}'
          '}');
    }
  } finally {
    rt.close();
  }
}
