/// ISOLATED PoC (not a product dependency): ONNX Runtime via Dart FFI
/// running Silero VAD (ONNX) on the development host.
///
/// What this proves (host only, NOT device evidence):
/// - ORT 1.24.1 loads via dart:ffi; OrtApi version pin + version
///   string check; env/session/tensor/run/release round-trip works
///   with the minimal handwritten bindings (lib/ort_min_bindings.dart).
/// - Silero contract implemented as documented upstream: input
///   [1,576] = 64-sample context + 512-sample chunk (16 kHz), state
///   [2,1,128] carried by the caller, sr scalar int64. Reset restores
///   exact determinism. Silence yields low speech probability.
///
/// Telemetry: run with ORT_DISABLE_TELEMETRY=1 in the environment
/// (the official 1.24.1 macOS binary contains no 1DS endpoints per
/// strings inspection; >=1.29 POSIX builds DO default telemetry ON
/// and would require a --no_telemetry custom build for any product
/// use — see docs/investigation/ort-silero-verification-2026-12-10.md).
///
/// Usage:
///   ORT_DISABLE_TELEMETRY=1 dart bin/silero_poc.dart \
///     --lib /path/to/libonnxruntime.dylib --model /path/to/silero_vad.onnx
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:schnee_poc_ort_silero/ort_runtime.dart';

void main(List<String> args) {
  String arg(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final libPath = arg('--lib', '/tmp/schnee_poc/ort/libonnxruntime.dylib');
  final modelPath = arg('--model', '/tmp/schnee_poc/model/silero_vad.onnx');
  final modelBytes = File(modelPath).readAsBytesSync();
  stdout.writeln('model bytes: ${modelBytes.length}');

  final rt = OrtRuntime.open(libPath, modelBytes);
  try {
    var context = Float32List(64);
    var state = Float32List(256);

    List<double> runSilence(int chunks) {
      context = Float32List(64);
      state = Float32List(256);
      final probs = <double>[];
      for (var c = 0; c < chunks; c++) {
        final input = Float32List(576)
          ..setAll(0, context)
          ..setAll(64, Float32List(512));
        final r = rt.runChunk(input, state, 16000, (newState, newContext) {
          state = newState;
          context = newContext;
        });
        if (c == 0) {
          stdout.writeln('output dims=${r.outDims} state dims=${r.stateDims}');
        }
        probs.add(r.prob);
      }
      return probs;
    }

    final p1 = runSilence(10);
    stdout.writeln(
        'silence probs: ${p1.map((p) => p.toStringAsFixed(4)).join(', ')}');
    if (p1.any((p) => p.isNaN || p < 0 || p >= 0.1)) {
      throw StateError('silence probabilities out of expected range: $p1');
    }
    final p2 = runSilence(10);
    for (var i = 0; i < p1.length; i++) {
      if (p1[i] != p2[i]) {
        throw StateError('reset determinism failed at chunk $i');
      }
    }
    stdout.writeln('reset determinism: PASS');

    var seed = 12345;
    double noise() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff - 0.5;
    }

    context = Float32List(64);
    state = Float32List(256);
    final noiseProbs = <double>[];
    for (var c = 0; c < 5; c++) {
      final chunk =
          Float32List.fromList([for (var i = 0; i < 512; i++) noise() * 0.5]);
      final input = Float32List(576)
        ..setAll(0, context)
        ..setAll(64, chunk);
      final r = rt.runChunk(input, state, 16000, (newState, newContext) {
        state = newState;
        context = newContext;
      });
      noiseProbs.add(r.prob);
    }
    stdout.writeln(
        'noise probs: ${noiseProbs.map((p) => p.toStringAsFixed(4)).join(', ')}');
    stdout.writeln('PoC RESULT: PASS (host only; device NOT_RUN)');
  } finally {
    rt.close();
  }
}
