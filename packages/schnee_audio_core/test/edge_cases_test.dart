import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

// Boundary/long-input functional tests (Lane 1 additional verification).
// These assert correctness at extremes, not real-device performance.

AudioFormat makeFormat({int ch = 1}) => AudioFormat(
      sampleRate: 48000,
      channelCount: ch,
      sampleFormat: SampleFormat.pcmInt16,
      streamId: 'edge',
      formatRevision: 1,
    );

void main() {
  group('AudioFrame boundaries', () {
    test('zero-length frame is valid and endPosition == startPosition', () {
      final f = AudioFrame(
          format: makeFormat(),
          startPosition: 42,
          data: Uint8List(0),
          sampleCount: 0);
      expect(f.endPosition, 42);
    });

    test('very large startPosition (2^62) stays exact', () {
      const big = 1 << 62;
      final f = AudioFrame(
          format: makeFormat(),
          startPosition: big,
          data: Uint8List(2),
          sampleCount: 1);
      expect(f.endPosition, big + 1);
    });

    test('stereo byte-length accounting (sampleCount * 2ch * 2B)', () {
      expect(
        () => AudioFrame(
            format: makeFormat(ch: 2),
            startPosition: 0,
            data: Uint8List(6),
            sampleCount: 2),
        throwsA(isA<FormatMismatchError>()),
      );
    });
  });

  group('cancellation mid-processing', () {
    test('cancelled token stops a step loop and propagates CancellationError',
        () {
      final token = SimpleCancellationToken();
      var processed = 0;
      expect(() {
        for (var i = 0; i < 100; i++) {
          token.throwIfCancelled();
          processed++;
          if (i == 4) {
            token.cancel();
          }
        }
      }, throwsA(isA<CancellationError>()));
      expect(processed, 5);
    });
  });

  group('scale (functional)', () {
    test('100k-entry TimeMap restores a middle range', () {
      const n = 100000;
      final entries = [
        for (var i = 0; i < n; i++)
          TimeMapEntry(
              derivedStart: i * 10,
              derivedEnd: i * 10 + 10,
              sourceStart: i * 10,
              sourceEnd: i * 10 + 10),
      ];
      final map = TimeMap(
        entries: entries,
        sourceStreamId: 'long',
        sourceFormatRevision: 1,
        sourceSampleRate: 48000,
        derivedSampleRate: 48000,
      );
      final r = restoreDerivedRange(map, 500005, 500015);
      expect(r.sourceStart, 500005);
      expect(r.sourceEnd, 500015);
      expect(r.gapCrossed, 0);
    });

    test('bounded queue at capacity 100k preserves FIFO order', () async {
      final q = InMemoryBoundedQueue<int>(capacity: 100000);
      for (var i = 0; i < 100000; i++) {
        expect(await q.enqueue(i), isTrue);
      }
      expect(q.isFull, isTrue);
      for (var i = 0; i < 100000; i++) {
        expect(await q.dequeue(), i);
      }
      await q.dispose();
    });
  });
}
