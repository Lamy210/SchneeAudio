/// Local micro-benchmark for pure-Dart pipeline logic (Lane 5).
///
/// Usage: `dart run tool/benchmark.dart`
///
/// Host JIT timings only — NOT evidence for device budgets (NFR-03
/// remains NOT_RUN on target hardware; see
/// docs/validation/benchmark-plan.md).
library;

import 'dart:convert';

import 'package:schnee_audio_core/schnee_audio_core.dart';

void measure(String name, void Function() body) {
  body(); // warm-up
  final sw = Stopwatch()..start();
  body();
  sw.stop();
  print(jsonEncode({
    'name': name,
    'elapsedMs': sw.elapsedMilliseconds,
    'note': 'host JIT, not device evidence (NOT_RUN for NFR-03)',
  }));
}

void main() {
  // 60 s of audio at 48 kHz, speech every 4 s (2400-sample bursts).
  final segments = [
    for (var i = 0; i < 15; i++)
      VadSegment(
        startSample: i * 192000,
        endSample: i * 192000 + 96000,
        confidence: 0.9,
        isLowConfidence: false,
      ),
  ];

  measure('compactVadSegments 60s', () {
    final r = compactVadSegments(
      segments,
      maxSilenceGapSamples: 4800,
      sourceSampleRate: 48000,
      derivedSampleRate: 16000,
    );
    if (r.entries.isEmpty) throw StateError('empty');
  });

  final compaction = compactVadSegments(
    segments,
    maxSilenceGapSamples: 4800,
    sourceSampleRate: 48000,
    derivedSampleRate: 16000,
  );
  final map = compaction.toTimeMap(
    sourceStreamId: 'bench',
    sourceFormatRevision: 1,
    sourceSampleRate: 48000,
    derivedSampleRate: 16000,
  );
  final externals = [
    for (var i = 0; i < 1000; i++)
      ExternalSegment(
          text: 'seg$i', derivedStart: i * 16, derivedEnd: i * 16 + 8),
  ];

  measure('alignSegments x1000', () {
    final r = alignSegments(map, externals);
    if (r.aligned.isEmpty) throw StateError('empty');
  });

  measure('buildChunkPlans 60s', () {
    final plans = buildChunkPlans(
      sourceSpanStart: 0,
      sourceSpanEnd: 2880000,
      maxChunkSamples: 480000,
      speechSegments: segments,
    );
    if (plans.isEmpty) throw StateError('empty');
  });
}
