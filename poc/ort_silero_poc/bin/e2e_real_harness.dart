/// ISOLATED E2E harness on REAL spliced speech (LibriSpeech dev-clean
/// utterances; see poc/e2e_real/prep_librispeech.py for provenance).
///
/// Pipeline: [optional 16k->48k->16k resample round-trip] ->
/// Silero VAD (ORT) -> segmentation (core) -> embedding
/// (TitaNet-Small ONNX via ORT, or mel-mean proxy for comparison) ->
/// integrateSpeakers (core) -> hypothesis JSON for DER/JER scoring
/// (poc/e2e_real/score_der.py).
///
/// This is a mechanics + agreement harness on spliced read speech,
/// NOT a diarization benchmark (no natural overlap interaction,
/// single mic, read speech). Real meeting DER remains NOT_RUN.
library;

import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pkgffi;
import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:schnee_poc_ort_silero/ort_runtime.dart';
import 'package:schnee_poc_ort_silero/titanet_frontend.dart';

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

List<VadSegment> vadSegments(List<double> probs) {
  final segments = <VadSegment>[];
  var runStart = -1;
  for (var i = 0; i <= probs.length; i++) {
    final speech = i < probs.length && probs[i] >= 0.5;
    if (speech && runStart < 0) runStart = i;
    if (!speech && runStart >= 0) {
      final start = runStart * 512;
      final end = i * 512;
      if (end - start >= 1600) {
        segments.add(VadSegment(
            startSample: start,
            endSample: end,
            confidence: 0.9,
            isLowConfidence: false));
      }
      runStart = -1;
    }
  }
  return segments;
}

List<double> melMeanEmbedding(Float32List samples16k, int start, int end) {
  final slice = Float32List.sublistView(samples16k, start, end);
  final frames =
      computeLogMelSpectrogram(slice, const LogMelConfig(sampleRate: 16000));
  if (frames.isEmpty) return List.filled(80, 0.0);
  final mean = Float64List(80);
  for (final f in frames) {
    for (var j = 0; j < 80; j++) {
      mean[j] += f[j];
    }
  }
  var norm = 0.0;
  for (var j = 0; j < 80; j++) {
    mean[j] /= frames.length;
    norm += mean[j] * mean[j];
  }
  norm = math.sqrt(norm);
  if (norm == 0) return List.filled(80, 0.0);
  return [for (var j = 0; j < 80; j++) mean[j] / norm];
}

void main(List<String> args) {
  String arg(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final libPath = arg('--lib', '/tmp/schnee_poc/ort/libonnxruntime.dylib');
  final sileroPath = arg('--silero', '/tmp/schnee_poc/model/silero_vad.onnx');
  final titanPath =
      arg('--titanet', '/tmp/schnee_poc/titanet/nemo_en_titanet_small.onnx');
  final inputPath = arg('--input', '/tmp/e2e_real/input.f32');
  final outDir = arg('--out-dir', '/tmp/e2e_real_out');

  final bytes = File(inputPath).readAsBytesSync();
  final native16 = Float32List.fromList([
    for (var i = 0; i < bytes.length; i += 4)
      ByteData.view(bytes.buffer).getFloat32(i, Endian.little),
  ]);
  Directory(outDir).createSync(recursive: true);

  final sileroRt = OrtRuntime.open(libPath, File(sileroPath).readAsBytesSync());
  final titanRt = OrtRuntime.open(libPath, File(titanPath).readAsBytesSync());
  try {
    final titanIn = titanRt.inputNames;
    final titanOut = titanRt.outputNames;
    stdout.writeln('titanet inputs=$titanIn outputs=$titanOut');

    List<double> titanEmbedding(Float32List samples16k, int start, int end) {
      final slice = Float32List.sublistView(samples16k, start, end);
      final fe = frontend(slice);
      final paddedT = fe.mel.length ~/ 80;
      final melPtr = pkgffi.calloc<ffi.Float>(fe.mel.length);
      melPtr.asTypedList(fe.mel.length).setAll(0, fe.mel);
      final lenPtr = pkgffi.calloc<ffi.Int64>(1)..value = fe.frames;
      try {
        if (!titanIn.contains('audio_signal') || !titanOut.contains('embs')) {
          throw StateError(
              'unexpected TitaNet graph: inputs=$titanIn outputs=$titanOut');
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
            elemType: 1,
          ),
        };
        if (titanIn.length > 1) {
          inputs['length'] = (
            data: lenPtr.cast<ffi.Void>(),
            bytes: 8,
            shape: [1],
            elemType: 7,
          );
        }
        final outputs =
            titanRt.runGeneric(inputs: inputs, outputNames: titanOut);
        return l2Norm(outputs['embs']!.toList());
      } finally {
        pkgffi.calloc
          ..free(melPtr)
          ..free(lenPtr);
      }
    }

    void runMode({
      required String label,
      required Float32List samples16k,
      required String embeddingKind,
    }) {
      final probs = sileroProbs(sileroRt, samples16k);
      final runs = vadSegments(probs);
      final segments = segmentRuns(
        [for (final r in runs) (start: r.startSample, end: r.endSample)],
        windowSamples: 24000,
        hopSamples: 12000,
      );
      final items = <SpeakerEmbedding>[];
      for (final seg in segments) {
        final emb = embeddingKind == 'titanet'
            ? titanEmbedding(samples16k, seg.start, seg.end)
            : melMeanEmbedding(samples16k, seg.start, seg.end);
        if (emb.every((v) => v == 0.0)) continue;
        items.add(SpeakerEmbedding(
          result: SpeakerResult(
            speakerId: 'prov',
            startPosition: seg.start,
            endPosition: seg.end,
            confidence: 0.9,
            modelId: embeddingKind == 'titanet'
                ? 'titanet-small-onnx-v1'
                : 'mel-mean-stub-v1',
            processingRevision: 1,
            isOverlap: false,
          ),
          embedding: emb,
        ));
      }
      final results = integrateSpeakers(
        items,
        similarityThreshold: embeddingKind == 'titanet' ? 0.5 : 0.85,
        ambiguousMargin: 0.1,
        linkage: SpeakerLinkage.centroid,
      );
      final hyp = {
        'mode': label,
        'embedding': embeddingKind,
        'vadSegments': runs.length,
        'hypothesis': [
          for (final r in results)
            {
              'speaker': r.speakerId,
              'startSec': r.startPosition / 16000,
              'endSec': r.endPosition / 16000,
            },
        ],
      };
      final outPath = '$outDir/hyp_$label.json';
      File(outPath).writeAsStringSync(jsonEncode(hyp));
      stdout.writeln(jsonEncode({
        'mode': label,
        'embedding': embeddingKind,
        'vadSegments': runs.length,
        'speakers': results.map((r) => r.speakerId).toSet().toList(),
        'hypothesisFile': outPath,
      }));
    }

    // Direct 16k path (no resampling damage).
    runMode(
        label: 'direct_titanet',
        samples16k: native16,
        embeddingKind: 'titanet');
    runMode(
        label: 'direct_proxy', samples16k: native16, embeddingKind: 'proxy');
    // Via 48k: upsample then downsample back (exercises resampler).
    final up48 = resampleFloat32WindowedSinc(native16, 16000, 48000,
        profile: ResamplerQualityProfile.balanced);
    final back16 = resampleFloat32WindowedSinc(up48, 48000, 16000,
        profile: ResamplerQualityProfile.balanced);
    runMode(
        label: 'via48_titanet', samples16k: back16, embeddingKind: 'titanet');
  } finally {
    sileroRt.close();
    titanRt.close();
  }
}
