/// ISOLATED PoC (not a product dependency): TitaNet-Small embedding
/// extraction via ONNX Runtime on the host.
///
/// Model file: THIRD-PARTY converted ONNX (`nemo_en_titanet_small.onnx`
/// from csukuangfj/speaker-embedding-models on HuggingFace, 40,257,283
/// bytes). The weights' license basis is the NGC TitaNet-Small card
/// (NeMo/Apache-2.0 reference); Large-variant cards conflict
/// (cc-by-4.0) — see docs/investigation/speaker-embedding-2026-12-10.md.
/// A product candidate would require self-export from the .nemo
/// checkpoint with parity verification (NOT_RUN here). Do not ship
/// this converted file.
library;

import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pkgffi;
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:schnee_poc_ort_silero/ort_runtime.dart';

Float32List speakerSignal(int rate, double f0, double seconds,
    {int phaseSeed = 0}) {
  final n = (rate * seconds).round();
  // Per-harmonic phase offsets: same speaker, different excerpt.
  final phases = [
    for (var h = 1; h <= 3; h++)
      ((phaseSeed * 2654435761 + h * 40503) % 6283) / 1000.0,
  ];
  return Float32List.fromList([
    for (var i = 0; i < n; i++)
      0.5 * math.sin(2 * math.pi * f0 * i / rate + phases[0]) +
          0.25 * math.sin(2 * math.pi * f0 * 2 * i / rate + phases[1]) +
          0.12 * math.sin(2 * math.pi * f0 * 3 * i / rate + phases[2]),
  ]);
}

/// NeMo-style frontend approximation: log-mel (our LogMelConfig),
/// per-feature standardization over time, zero-pad frame count to a
/// multiple of 16. (Exact NeMo preprocessor parity is NOT claimed;
/// both speakers go through the identical frontend here.)
({Float32List mel, int frames}) frontend(Float32List samples16k) {
  final frames = computeLogMelSpectrogram(
      samples16k, const LogMelConfig(sampleRate: 16000));
  final t = frames.length;
  final bins = frames.first.length;
  final mean = Float64List(bins);
  for (final f in frames) {
    for (var j = 0; j < bins; j++) {
      mean[j] += f[j];
    }
  }
  for (var j = 0; j < bins; j++) {
    mean[j] /= t;
  }
  final std = Float64List(bins);
  for (final f in frames) {
    for (var j = 0; j < bins; j++) {
      final d = f[j] - mean[j];
      std[j] += d * d;
    }
  }
  for (var j = 0; j < bins; j++) {
    std[j] = math.sqrt(std[j] / t);
    if (std[j] == 0) std[j] = 1;
  }
  final paddedT = ((t + 15) ~/ 16) * 16;
  final mel = Float32List(bins * paddedT);
  for (var i = 0; i < t; i++) {
    for (var j = 0; j < bins; j++) {
      mel[j * paddedT + i] = (frames[i][j] - mean[j]) / std[j];
    }
  }
  return (mel: mel, frames: t);
}

List<double> l2Norm(List<double> v) {
  var n = 0.0;
  for (final x in v) {
    n += x * x;
  }
  n = math.sqrt(n);
  return n == 0 ? v : [for (final x in v) x / n];
}

double cosine(List<double> a, List<double> b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

void main(List<String> args) {
  String arg(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final libPath = arg('--lib', '/tmp/schnee_poc/ort/libonnxruntime.dylib');
  final modelPath =
      arg('--model', '/tmp/schnee_poc/titanet/nemo_en_titanet_small.onnx');
  final modelBytes = File(modelPath).readAsBytesSync();
  stdout.writeln('model bytes: ${modelBytes.length}');

  final rt = OrtRuntime.open(libPath, modelBytes);
  try {
    final inNames = rt.inputNames;
    final outNames = rt.outputNames;
    stdout.writeln('inputs: $inNames outputs: $outNames');

    List<double> embeddingFor(Float32List samples16k) {
      final fe = frontend(samples16k);
      final melPtr = pkgffi.calloc<ffi.Float>(fe.mel.length);
      melPtr.asTypedList(fe.mel.length).setAll(0, fe.mel);
      final lenPtr = pkgffi.calloc<ffi.Int64>(1)..value = fe.frames;
      try {
        final paddedT = fe.mel.length ~/ 80;
        // Input names from introspection: first is mel, second (if
        // present) is the length tensor.
        final inputs = <String,
            ({
          ffi.Pointer<ffi.Void> data,
          int bytes,
          List<int> shape,
          int elemType
        })>{
          inNames[0]: (
            data: melPtr.cast<ffi.Void>(),
            bytes: fe.mel.length * 4,
            shape: [1, 80, paddedT],
            elemType: 1, // FLOAT
          ),
        };
        if (inNames.length > 1) {
          inputs[inNames[1]] = (
            data: lenPtr.cast<ffi.Void>(),
            bytes: 8,
            shape: [1],
            elemType: 7, // INT64
          );
        }
        final outputs = rt.runGeneric(inputs: inputs, outputNames: outNames);
        // Pick the embedding output: prefer a name containing
        // 'embed', else the last output.
        final embName = outNames.firstWhere(
          (n) => n.toLowerCase().contains('embed'),
          orElse: () => outNames.last,
        );
        return l2Norm(outputs[embName]!.toList());
      } finally {
        pkgffi.calloc
          ..free(melPtr)
          ..free(lenPtr);
      }
    }

    final embA1 = embeddingFor(speakerSignal(16000, 120, 2.0));
    final embA2 = embeddingFor(speakerSignal(16000, 120, 2.0, phaseSeed: 7));
    final embB = embeddingFor(speakerSignal(16000, 200, 2.0));
    final same = cosine(embA1, embA2);
    final diff = cosine(embA1, embB);
    stdout.writeln('embedding dim: ${embA1.length}');
    stdout.writeln('cosine same-speaker(A,A): $same');
    stdout.writeln('cosine diff-speaker(A,B): $diff');
    if (!(same > diff)) {
      throw StateError('expected same-speaker cosine > diff-speaker');
    }
    stdout.writeln('PoC RESULT: PASS (host only; device NOT_RUN)');
  } finally {
    rt.close();
  }
}
