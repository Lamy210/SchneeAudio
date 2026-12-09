import 'dart:async';
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

// Regression tests for independent-review findings (2026-12-10):
// TimeMap contiguity/gap consistency, restore end clamp, tiny-run
// floor handling, zero-vector rejection, drop stream/dispose notice,
// cancellation context, owned-copy helper.

TimeMapEntry entry(int ds, int de, int ss, int se, {int? gap}) => TimeMapEntry(
    derivedStart: ds,
    derivedEnd: de,
    sourceStart: ss,
    sourceEnd: se,
    gapBefore: gap);

TimeMap mapWith(List<TimeMapEntry> entries,
        {int src = 48000, int der = 16000, int revision = 1}) =>
    TimeMap(
      entries: entries,
      sourceStreamId: 's',
      sourceFormatRevision: 1,
      sourceSampleRate: src,
      derivedSampleRate: der,
      revision: revision,
    );

void main() {
  group('TimeMap structural validation', () {
    test('non-contiguous derived entries rejected', () {
      expect(() => mapWith([entry(0, 100, 0, 300), entry(150, 250, 300, 600)]),
          throwsA(isA<FormatMismatchError>()));
    });

    test('first entry must start at derived 0 with null gapBefore', () {
      expect(() => mapWith([entry(5, 100, 0, 300)]),
          throwsA(isA<FormatMismatchError>()));
      expect(() => mapWith([entry(0, 100, 0, 300, gap: 10)]),
          throwsA(isA<FormatMismatchError>()));
    });

    test('gapBefore must match the deleted source gap exactly', () {
      expect(
          () => mapWith(
              [entry(0, 100, 0, 300), entry(100, 200, 400, 700, gap: 50)]),
          throwsA(isA<FormatMismatchError>()));
      expect(() => mapWith([entry(0, 100, 0, 300), entry(100, 200, 400, 700)]),
          throwsA(isA<FormatMismatchError>()));
      // Correct recording passes.
      expect(
          mapWith([entry(0, 100, 0, 300), entry(100, 200, 400, 700, gap: 100)])
              .entries,
          hasLength(2));
    });

    test('source overlap and revision 0 rejected', () {
      expect(
          () => mapWith(
              [entry(0, 100, 0, 300), entry(100, 200, 250, 550, gap: 0)]),
          throwsA(isA<FormatMismatchError>()));
      expect(() => mapWith([entry(0, 100, 0, 300)], revision: 0),
          throwsA(isA<FormatMismatchError>()));
    });
  });

  group('restore end clamp (source rate lower than derived)', () {
    test('one derived sample at 48k from 16k source restores non-empty', () {
      // source 16000 -> derived 48000, entry derived 0..30 = source 0..10
      final map = mapWith([entry(0, 30, 0, 10)], src: 16000, der: 48000);
      final r = restoreDerivedRange(map, 0, 1);
      expect(r.sourceStart, 0);
      expect(r.sourceEnd, 1, reason: 'floor would give 0; clamp keeps 1');
    });
  });

  group('compaction tiny-run floor handling', () {
    test('run flooring to 0 derived samples is dropped and counted', () {
      final result = compactVadSegments(
        [
          VadSegment(
              startSample: 0,
              endSample: 2,
              confidence: 0.9,
              isLowConfidence: false),
          VadSegment(
              startSample: 1000,
              endSample: 4000,
              confidence: 0.9,
              isLowConfidence: false),
        ],
        maxSilenceGapSamples: 10,
        sourceSampleRate: 48000,
        derivedSampleRate: 16000,
      );
      // 2 source samples -> floor(2/3)=0 derived -> dropped, counted removed.
      expect(result.entries, hasLength(1));
      expect(result.runs, [(start: 1000, end: 4000)]);
      // Dropped tiny samples count as removed; the 998-sample silence
      // before the first effective run is leading silence (not counted,
      // consistent with the leading-gap rule).
      expect(result.removedSamples, 2);
    });
  });

  group('speaker integration guards', () {
    test('zero embedding vector rejected', () {
      expect(
          () => SpeakerEmbedding(
                result: SpeakerResult(
                    speakerId: 'prov',
                    startPosition: 0,
                    endPosition: 10,
                    modelId: 'm',
                    processingRevision: 1,
                    isOverlap: false),
                embedding: [0.0, 0.0],
              ),
          throwsArgumentError);
    });
  });

  group('bounded queue drop visibility', () {
    test('droppedItems stream reports evictions and dispose discards',
        () async {
      final q = InMemoryBoundedQueue<int>(
          capacity: 2, dropPolicy: DropPolicy.dropOldest);
      final dropped = <int>[];
      final sub = q.droppedItems.listen(dropped.add);
      await q.enqueue(1);
      await q.enqueue(2);
      await q.enqueue(3); // evicts 1
      await q.dispose(); // discards 2 and 3
      await Future<void>.delayed(Duration.zero);
      expect(dropped, [1, 2, 3]);
      await sub.cancel();
    });

    test('cancellation carries stream context', () {
      final token = SimpleCancellationToken(streamId: 'mic', formatRevision: 9);
      token.cancel();
      expect(
          token.throwIfCancelled,
          throwsA(isA<CancellationError>()
              .having((e) => e.streamId, 'streamId', 'mic')
              .having((e) => e.formatRevision, 'formatRevision', 9)));
    });
  });

  group('AudioFrame.toOwnedCopy', () {
    test('borrowed view copies bytes and marks owned; owned is identity', () {
      final format = AudioFormat(
          sampleRate: 16000,
          channelCount: 1,
          sampleFormat: SampleFormat.pcmInt16,
          streamId: 's',
          formatRevision: 1);
      final source = Uint8List.fromList([1, 0, 2, 0]);
      final borrowed = AudioFrame(
          format: format,
          startPosition: 0,
          data: source,
          sampleCount: 2,
          isOwned: false);
      final copy = borrowed.toOwnedCopy();
      expect(copy.isOwned, isTrue);
      source[0] = 99;
      expect(copy.data.lengthInBytes, 4);
      expect((copy.data.buffer.asUint8List())[0], 1,
          reason: 'copy must be independent of the source buffer');
      expect(identical(borrowed, borrowed), isTrue);
      final owned = AudioFrame(
          format: format, startPosition: 0, data: Uint8List(2), sampleCount: 1);
      expect(identical(owned.toOwnedCopy(), owned), isTrue);
    });
  });
}
