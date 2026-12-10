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
import 'package:schnee_poc_ort_silero/ort_runtime.dart';
import 'package:schnee_poc_ort_silero/titanet_frontend.dart';

Float32List speakerSignal(int rate, double f0, double seconds,
    {int phaseSeed = 0}) {
  final n = (rate * seconds).round();
  // Per-harmonic phase offsets only: steady spectrum is essentially
  // identical, so this checks execution + f0 sensitivity, NOT
  // speaker identity on real speech (real-speech identity NOT_RUN).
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
        // Identify by name (audio_signal/length); positional fallback
        // would silently misbind on a different model variant.
        if (!inNames.contains('audio_signal')) {
          throw StateError('expected audio_signal input, got $inNames');
        }
        final inputs = <String,
            ({
          ffi.Pointer<ffi.Void> data,
          int bytes,
          List<int> shape,
          int elemType
        })>{
          'audio_signal': (
            data: melPtr.cast<ffi.Void>(),
            bytes: fe.mel.length * 4,
            shape: [1, 80, paddedT],
            elemType: 1, // FLOAT
          ),
        };
        if (inNames.length > 1) {
          inputs['length'] = (
            data: lenPtr.cast<ffi.Void>(),
            bytes: 8,
            shape: [1],
            elemType: 7, // INT64
          );
        }
        final outputs = rt.runGeneric(inputs: inputs, outputNames: outNames);
        // Embedding output identified by name; never guess by position.
        if (!outNames.contains('embs')) {
          throw StateError('expected embs output, got $outNames');
        }
        const embName = 'embs';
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
    stdout.writeln(
        'PoC RESULT: PASS (host only; f0-sensitivity + graph execution only - speaker identity on real speech NOT_RUN; device NOT_RUN)');
  } finally {
    rt.close();
  }
}
