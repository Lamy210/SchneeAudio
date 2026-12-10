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
  final titanPath = arg('--titanet', '/tmp/titanet_export/titanet_self.onnx');
  final inputPath = arg('--input', '/tmp/e2e_real/input.f32');
  final outDir = arg('--out-dir', '/tmp/e2e_real_out');
  final gtPath = arg('--gt', '');
  final simThreshold = double.tryParse(arg('--sim-threshold', '0.5')) ?? -999;
  final scdThreshold = double.tryParse(arg('--scd-threshold', '0.3')) ?? -999;
  if (scdThreshold.isNaN || scdThreshold < -1 || scdThreshold > 1) {
    throw StateError(
        '--scd-threshold must be a number in [-1, 1], got ${arg('--scd-threshold', '0.3')}');
  }
  final expandPad = int.tryParse(arg('--expand-pad', '1280')) ?? -1;
  if (expandPad < 0) {
    throw StateError('--expand-pad must be a non-negative integer');
  }
  if (simThreshold.isNaN || simThreshold < -1 || simThreshold > 1) {
    throw StateError(
        '--sim-threshold must be a number in [-1, 1], got ${arg('--sim-threshold', '0.5')}');
  }

  final bytes = File(inputPath).readAsBytesSync();
  final native16 = Float32List.fromList([
    for (var i = 0; i < bytes.length; i += 4)
      ByteData.view(bytes.buffer).getFloat32(i, Endian.little),
  ]);
  Directory(outDir).createSync(recursive: true);

  // Optional ground truth for oracle modes (DER cause decomposition).
  final List<({int start, int end})> oracleSegs;
  if (gtPath.isEmpty) {
    oracleSegs = const [];
  } else {
    final doc = jsonDecode(File(gtPath).readAsStringSync()) as Map;
    final segs = doc['segments'] as List;
    if (segs.isEmpty) {
      throw StateError('--gt $gtPath contains no segments');
    }
    oracleSegs = [
      for (final seg in segs)
        (
          start: ((seg['startSec'] as num) * 16000).round(),
          end: ((seg['endSec'] as num) * 16000).round(),
        ),
    ];
    for (final seg in oracleSegs) {
      if (seg.start < 0 || seg.end < seg.start || seg.end > native16.length) {
        throw StateError('GT segment (${seg.start}, ${seg.end}) out of '
            'range [0, ${native16.length}]');
      }
    }
  }

  final sileroRt = OrtRuntime.open(libPath, File(sileroPath).readAsBytesSync());
  final titanRt = OrtRuntime.open(libPath, File(titanPath).readAsBytesSync());
  try {
    final titanIn = titanRt.inputNames;
    final titanOut = titanRt.outputNames;
    stdout.writeln('titanet inputs=$titanIn outputs=$titanOut');

    List<double> titanEmbedding(Float32List samples16k, int start, int end) {
      final slice = Float32List.sublistView(samples16k, start, end);
      final fe = frontend(slice);
      final framesT = fe.mel.length ~/ 80;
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
            shape: [1, 80, framesT],
            elemType: 1,
          ),
        };
        if (titanIn.contains('length')) {
          inputs['length'] = (
            data: lenPtr.cast<ffi.Void>(),
            bytes: 8,
            shape: [1],
            elemType: 7,
          );
        }
        final outputs =
            titanRt.runGeneric(inputs: inputs, outputNames: titanOut);
        final embs = outputs['embs'];
        if (embs == null) {
          throw StateError('embs output missing from ${outputs.keys}');
        }
        return l2Norm(embs.toList());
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
      String vadKind = 'single',
      String clusterKind = 'online',
      double prepareSec = 0.0,
      int windowSamples = 24000,
      String segKind = 'vad', // 'vad' | 'oracleVad' | 'oracleSeg'
      bool scd = false,
    }) {
      final sw = Stopwatch()..start();
      final probs =
          segKind == 'vad' ? sileroProbs(sileroRt, samples16k) : <double>[];
      // 'single': legacy fixed 0.5 threshold. 'hysteresis': core
      // hysteresisSpeechRuns with Silero defaults at 16 kHz
      // (onset .5 / offset .35, min_speech 250ms, min_silence 100ms;
      // step = 512 samples -> 4000 / 1600 samples).
      final List<({int start, int end})> runRanges;
      if (segKind == 'oracleVad') {
        runRanges = oracleSegs;
      } else if (vadKind == 'hysteresis' ||
          vadKind == 'flat' ||
          vadKind == 'lenient') {
        // 'flat' is the control: onset==offset (no deadband) with the
        // same min_speech/min_silence post-processing, so hyst-vs-flat
        // isolates the deadband effect from the post-processing bundle.
        // 'lenient': lower onset/offset (0.35/0.20) to trade false
        // alarms for fewer boundary misses (oracle decomposition
        // showed VAD miss dominates DER on these fixtures).
        runRanges = hysteresisSpeechRuns(
          probs,
          samplesPerStep: 512,
          onsetThreshold: vadKind == 'lenient' ? 0.35 : 0.5,
          offsetThreshold:
              vadKind == 'lenient' ? 0.2 : (vadKind == 'flat' ? 0.5 : 0.35),
          minSpeechSamples: 4000,
          minSilenceSamples: 1600,
        );
      } else if (vadKind == 'expand') {
        // Boundary correction: widen single-threshold VAD runs by
        // 80ms (1280 samples) before segmentation.
        runRanges = expandSpeechRuns(
          [
            for (final r in vadSegments(probs))
              (start: r.startSample, end: r.endSample),
          ],
          padSamples: expandPad,
          totalSamples: samples16k.length,
        );
      } else {
        runRanges = [
          for (final r in vadSegments(probs))
            (start: r.startSample, end: r.endSample),
        ];
      }
      // Non-overlapping windows (hop == window): speaker-integration
      // inputs must be time-disjoint (cannot-link contract in core).
      // Overlapping hop windows of one run would be forced apart.
      final segments = segKind == 'oracleSeg'
          ? oracleSegs
          : segmentRuns(
              runRanges,
              windowSamples: windowSamples,
              hopSamples: windowSamples,
            );
      // SCD: optionally split long segments at the FIRST sub-window
      // embedding discontinuity (4 sub-windows, single cut only;
      // further change points in the remainder are not split).
      final effectiveSegments = <({int start, int end})>[];
      for (final seg in segments) {
        final len = seg.end - seg.start;
        if (!scd || len < 16000) {
          effectiveSegments.add(seg);
          continue;
        }
        final subLen = len ~/ 4;
        final subEmbs = [
          for (var k = 0; k < 4; k++)
            embeddingKind == 'titanet'
                ? titanEmbedding(samples16k, seg.start + k * subLen,
                    seg.start + (k + 1) * subLen)
                : melMeanEmbedding(samples16k, seg.start + k * subLen,
                    seg.start + (k + 1) * subLen),
        ];
        final cps = detectSpeakerChangePoints(subEmbs, threshold: scdThreshold);
        if (cps.isEmpty) {
          effectiveSegments.add(seg);
        } else {
          final cut = seg.start + cps.first * subLen;
          effectiveSegments.add((start: seg.start, end: cut));
          effectiveSegments.add((start: cut, end: seg.end));
        }
      }
      final items = <SpeakerEmbedding>[];
      var droppedZeroEmbedding = 0;
      for (final seg in effectiveSegments) {
        final emb = embeddingKind == 'titanet'
            ? titanEmbedding(samples16k, seg.start, seg.end)
            : melMeanEmbedding(samples16k, seg.start, seg.end);
        if (emb.every((v) => v == 0.0)) {
          droppedZeroEmbedding++;
          continue;
        }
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
      final threshold = embeddingKind == 'titanet' ? simThreshold : 0.85;
      final results = clusterKind == 'ahc'
          ? clusterSpeakersAhc(
              items,
              similarityThreshold: threshold,
              linkage: AhcLinkage.average,
            )
          : integrateSpeakers(
              items,
              similarityThreshold: threshold,
              ambiguousMargin: 0.1,
              linkage: SpeakerLinkage.centroid,
            );
      sw.stop();
      final audioSec = samples16k.length / 16000.0;
      final elapsedSec = sw.elapsedMicroseconds / 1e6 + prepareSec;
      final hyp = {
        'mode': label,
        'embedding': embeddingKind,
        'simThreshold': embeddingKind == 'titanet' ? simThreshold : 0.85,
        'titanetModel': embeddingKind == 'titanet' ? titanPath : null,
        'gt': gtPath.isEmpty ? null : gtPath,
        'vad': vadKind,
        'segmentation': segKind,
        'scd': scd,
        'scdThreshold': scd ? scdThreshold : null,
        'expandPadSamples': vadKind == 'expand' ? expandPad : null,
        'effectiveSegments': effectiveSegments.length,
        'droppedZeroEmbedding': droppedZeroEmbedding,
        'windowSamples': windowSamples,
        'clustering': clusterKind,
        'elapsedSec': elapsedSec,
        'rtf': audioSec == 0 ? 0.0 : elapsedSec / audioSec,
        'vadSegments': runRanges.length,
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
        'vad': vadKind,
        'clustering': clusterKind,
        'elapsedSec': elapsedSec,
        'rtf': audioSec == 0 ? 0.0 : elapsedSec / audioSec,
        'vadSegments': runRanges.length,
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
    // A/B variants (same fixture): hysteresis VAD and/or offline AHC.
    runMode(
        label: 'direct_titanet_hyst',
        samples16k: native16,
        embeddingKind: 'titanet',
        vadKind: 'hysteresis');
    runMode(
        label: 'direct_titanet_ahc',
        samples16k: native16,
        embeddingKind: 'titanet',
        clusterKind: 'ahc');
    runMode(
        label: 'direct_titanet_hyst_ahc',
        samples16k: native16,
        embeddingKind: 'titanet',
        vadKind: 'hysteresis',
        clusterKind: 'ahc');
    // Flat control (no deadband, same post-processing) to isolate the
    // hysteresis deadband effect from the min_speech/min_silence bundle.
    runMode(
        label: 'direct_titanet_flat',
        samples16k: native16,
        embeddingKind: 'titanet',
        vadKind: 'flat');
    runMode(
        label: 'direct_titanet_flat_ahc',
        samples16k: native16,
        embeddingKind: 'titanet',
        vadKind: 'flat',
        clusterKind: 'ahc');
    // Oracle decomposition: GT speech runs (oracleVad) or GT segments
    // (oracleSeg) isolate VAD/segmentation error from embedding+
    // clustering error. Requires --gt.
    if (oracleSegs.isNotEmpty) {
      runMode(
          label: 'oracle_ahc',
          samples16k: native16,
          embeddingKind: 'titanet',
          clusterKind: 'ahc',
          segKind: 'oracleVad');
      runMode(
          label: 'oracle_seg_ahc',
          samples16k: native16,
          embeddingKind: 'titanet',
          clusterKind: 'ahc',
          segKind: 'oracleSeg');
      runMode(
          label: 'oracle_seg_online',
          samples16k: native16,
          embeddingKind: 'titanet',
          segKind: 'oracleSeg');
    }
    runMode(
        label: 'direct_titanet_lenient_ahc',
        samples16k: native16,
        embeddingKind: 'titanet',
        vadKind: 'lenient',
        clusterKind: 'ahc');
    // Shorter embedding windows (0.75s): turn-boundary resolution vs
    // embedding reliability trade-off.
    runMode(
        label: 'direct_titanet_ahc_w12k',
        samples16k: native16,
        embeddingKind: 'titanet',
        clusterKind: 'ahc',
        windowSamples: 12000);
    // Boundary correction (expand) and SCD split variants.
    runMode(
        label: 'direct_titanet_expand_ahc',
        samples16k: native16,
        embeddingKind: 'titanet',
        vadKind: 'expand',
        clusterKind: 'ahc');
    runMode(
        label: 'direct_titanet_scd_ahc',
        samples16k: native16,
        embeddingKind: 'titanet',
        clusterKind: 'ahc',
        scd: true);
    runMode(
        label: 'direct_titanet_expand_scd_ahc',
        samples16k: native16,
        embeddingKind: 'titanet',
        vadKind: 'expand',
        clusterKind: 'ahc',
        scd: true);
    // Via 48k: upsample then downsample back (exercises resampler).
    // Resample time is measured and included in this mode's RTF.
    final resampleSw = Stopwatch()..start();
    final up48 = resampleFloat32WindowedSinc(native16, 16000, 48000,
        profile: ResamplerQualityProfile.balanced);
    final back16 = resampleFloat32WindowedSinc(up48, 48000, 16000,
        profile: ResamplerQualityProfile.balanced);
    resampleSw.stop();
    final resampleSec = resampleSw.elapsedMicroseconds / 1e6;
    runMode(
        label: 'via48_titanet',
        samples16k: back16,
        embeddingKind: 'titanet',
        prepareSec: resampleSec);
  } finally {
    sileroRt.close();
    titanRt.close();
  }
}
