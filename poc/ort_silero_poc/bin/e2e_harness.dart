/// ISOLATED E2E harness (not a product component):
/// resample -> Silero VAD -> segmentation -> mel-mean proxy embedding
/// -> speaker integration -> frame-level agreement vs ground truth.
///
/// The embedding here is a labeled PROXY (mean log-mel vector,
/// modelId `mel-mean-stub-v1`), NOT a speaker embedding model. This
/// harness verifies pipeline mechanics and measurement plumbing on
/// synthetic two-speaker signals; it does not measure real speaker
/// diarization quality (DER/JER on real speech remains NOT_RUN).
///
/// Usage:
///   ORT_DISABLE_TELEMETRY=1 dart bin/e2e_harness.dart \
///     --lib <libonnxruntime.dylib> --model <silero_vad.onnx>
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';

import 'package:schnee_poc_ort_silero/ort_runtime.dart';

class _Region {
  final double start;
  final double end;
  final String speaker; // 'A' | 'B'
  const _Region(this.start, this.end, this.speaker);
}

const _truth = <_Region>[
  _Region(0.5, 2.0, 'A'),
  _Region(2.2, 2.8, 'B'),
  _Region(3.0, 4.0, 'A'),
  _Region(4.5, 5.5, 'B'),
  _Region(6.0, 6.5, 'A'), // overlap region (both, below)
  _Region(6.0, 6.5, 'B'),
];

double _f0(String speaker) => speaker == 'A' ? 120.0 : 200.0;

double signalAt(double t, int rate) {
  var v = 0.0;
  for (final r in _truth) {
    if (t < r.start || t >= r.end) continue;
    final local = (t - r.start) / (r.end - r.start);
    final env = math.sin(math.pi * local);
    final f0 = _f0(r.speaker);
    var s = 0.0;
    for (var h = 1; h <= 10; h++) {
      s += (1.0 / h) * math.sin(2 * math.pi * f0 * h * t);
    }
    v += 0.4 * env * s;
  }
  return v;
}

Float32List generate(int rate) => Float32List.fromList([
      for (var i = 0; i < rate * 7; i++) signalAt(i / rate, rate),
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
        // >=100ms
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

List<SpeakerResult> runPipeline(Float32List resampled, List<VadSegment> runs) {
  final segments = segmentRuns(
    [for (final r in runs) (start: r.startSample, end: r.endSample)],
    windowSamples: 24000, // 1.5s
    hopSamples: 12000, // 0.75s
  );
  final items = <SpeakerEmbedding>[];
  for (final seg in segments) {
    final emb = melMeanEmbedding(resampled, seg.start, seg.end);
    if (emb.every((v) => v == 0.0)) continue;
    items.add(SpeakerEmbedding(
      result: SpeakerResult(
        speakerId: 'prov',
        startPosition: seg.start,
        endPosition: seg.end,
        confidence: 0.9,
        modelId: 'mel-mean-stub-v1',
        processingRevision: 1,
        isOverlap: false,
      ),
      embedding: emb,
    ));
  }
  return integrateSpeakers(
    items,
    similarityThreshold: 0.95,
    ambiguousMargin: 0.1,
    linkage: SpeakerLinkage.centroid,
  );
}

String? gtAt(int frameStart) {
  final t = frameStart / 16000;
  final speakers = _truth
      .where((r) => t >= r.start && t < r.end)
      .map((r) => r.speaker)
      .toSet();
  if (speakers.length > 1) return 'overlap';
  return speakers.isEmpty ? null : speakers.first;
}

Map<String, Object?> evaluate(List<SpeakerResult> results, int totalSamples) {
  const grid = 1600; // 100ms at 16kHz
  var correct = 0, confusion = 0, miss = 0, falseAlarm = 0, overlapFrames = 0;
  final mapping = <String, String>{};
  final pairCounts = <String, int>{};
  for (final r in results) {
    for (var s = r.startPosition; s < r.endPosition; s += grid) {
      final gt = gtAt(s);
      if (gt == null || gt == 'overlap') continue;
      final key = '${r.speakerId}->$gt';
      pairCounts[key] = (pairCounts[key] ?? 0) + 1;
    }
  }
  final sortedPairs = pairCounts.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final usedGt = <String>{};
  for (final e in sortedPairs) {
    final pred = e.key.split('->').first;
    final gt = e.key.split('->').last;
    if (mapping.containsKey(pred) || usedGt.contains(gt)) continue;
    mapping[pred] = gt;
    usedGt.add(gt);
  }
  for (var s = 0; s + grid <= totalSamples; s += grid) {
    final gt = gtAt(s);
    String? pred;
    for (final r in results) {
      if (s >= r.startPosition && s < r.endPosition) {
        pred = mapping[r.speakerId];
        break;
      }
    }
    if (gt == 'overlap') {
      overlapFrames++;
      continue;
    }
    if (gt == null && pred == null) correct++;
    if (gt == null && pred != null) falseAlarm++;
    if (gt != null && pred == null) miss++;
    if (gt != null && pred == gt) correct++;
    if (gt != null && pred != null && pred != gt) confusion++;
  }
  final total = correct + confusion + miss + falseAlarm;
  return {
    'detectedSpeakers': mapping.length,
    'mapping': mapping,
    'frameAccuracy': total == 0 ? 0 : correct / total,
    'confusionFrames': confusion,
    'missFrames': miss,
    'falseAlarmFrames': falseAlarm,
    'overlapFramesExcluded': overlapFrames,
  };
}

void main(List<String> args) {
  String arg(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final libPath = arg('--lib', '/tmp/schnee_poc/ort/libonnxruntime.dylib');
  final modelPath = arg('--model', '/tmp/schnee_poc/model/silero_vad.onnx');
  final modelBytes = File(modelPath).readAsBytesSync();

  final source48 = generate(48000);
  final resampled = resampleFloat32WindowedSinc(source48, 48000, 16000,
      profile: ResamplerQualityProfile.balanced);

  final rt = OrtRuntime.open(libPath, modelBytes);
  try {
    final probs = sileroProbs(rt, resampled);
    final sileroRuns = vadSegments(probs);

    // Mode 1: real Silero VAD on synthetic tones (OOD diagnostic).
    final sileroResults = runPipeline(resampled, sileroRuns);
    final sileroEval = evaluate(sileroResults, resampled.length);
    final probAt = <double, double>{};
    for (final t in [1.0, 2.5, 3.5, 5.0, 6.2]) {
      final idx = (t * 16000 / 512).floor().clamp(0, probs.length - 1);
      probAt[t] = probs.isEmpty ? 0 : probs[idx];
    }
    stdout.writeln('{'
        '"mode":"silero-vad",'
        '"maxVadProb":${probs.isEmpty ? 0 : probs.reduce(math.max)},'
        '"vadRangesSec":${sileroRuns.map((r) => [
              r.startSample / 16000,
              r.endSample / 16000
            ]).toList()},'
        '"probAtSec":$probAt,'
        '"eval":$sileroEval,'
        '"note":"synthetic tones are OOD for Silero; see oracle mode"'
        '}');

    // Mode 2: oracle VAD (ground-truth speech ranges) isolates the
    // segmentation/embedding/clustering/TimeMap mechanics.
    final oracleRuns = [
      for (final r in _truth)
        VadSegment(
            startSample: (r.start * 16000).round(),
            endSample: (r.end * 16000).round(),
            confidence: 1.0,
            isLowConfidence: false),
    ];
    final oracleResults = runPipeline(resampled, oracleRuns);
    final oracleEval = evaluate(oracleResults, resampled.length);
    stdout.writeln('{'
        '"mode":"oracle-vad",'
        '"eval":$oracleEval,'
        '"note":"pipeline mechanics with mel-mean proxy embedding; not DER"'
        '}');
  } finally {
    rt.close();
  }
}
