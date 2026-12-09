import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

// Lane 3 connection-independent contract tests: ring semantics and
// session lifecycle. These are pure-Dart model tests; native transport
// behavior on devices remains NOT_RUN.

AudioFormat pcm16({int ch = 1, int rate = 16000, int rev = 1}) => AudioFormat(
    sampleRate: rate,
    channelCount: ch,
    sampleFormat: SampleFormat.pcmInt16,
    streamId: 'mic',
    formatRevision: rev);

Uint8List seqBytes(int startByte, int count) => Uint8List.fromList(
    [for (var i = 0; i < count; i++) (startByte + i) & 0xFF]);

void main() {
  group('PcmRingBuffer', () {
    test('wrap-around preserves byte order', () {
      final ring = PcmRingBuffer(capacityFrames: 4, bytesPerFrame: 1);
      ring.write(seqBytes(0, 3));
      final first = ring.drain(3);
      expect(first.bytes, [0, 1, 2]);
      expect(first.startPosition, 0);
      // Write 4 more (positions 3..6, wraps storage), read 2 + 2.
      ring.write(seqBytes(3, 4));
      final a = ring.drain(2);
      final b = ring.drain(2);
      expect(a.bytes, [3, 4]);
      expect(a.startPosition, 3);
      expect(b.bytes, [5, 6]);
      expect(b.startPosition, 5);
      expect(ring.availableFrames, 0);
    });

    test('overflow loses oldest unread and counts it exactly once', () {
      final ring = PcmRingBuffer(capacityFrames: 4, bytesPerFrame: 2);
      expect(ring.write(seqBytes(0, 12)), 2, // 6 frames into capacity 4
          reason: 'oversized write keeps only the last 4 frames');
      final drained = ring.drain(10);
      expect(drained.bytes.length, 8);
      expect(drained.startPosition, 2, reason: 'frames 0,1 were lost');
      expect(drained.lostFramesSinceLastRead, 2);
      final again = ring.drain(10);
      expect(again.lostFramesSinceLastRead, 0,
          reason: 'loss is reported exactly once');
      expect(ring.stats.droppedFrames, 2);
      expect(ring.stats.dropEvents, 1);
    });

    test('partial-frame writes rejected; capacity validated', () {
      final ring = PcmRingBuffer(capacityFrames: 4, bytesPerFrame: 2);
      expect(() => ring.write(seqBytes(0, 3)), throwsArgumentError);
      expect(() => PcmRingBuffer(capacityFrames: 0, bytesPerFrame: 2),
          throwsArgumentError);
    });
  });

  group('RecordingSession lifecycle', () {
    RecordingSession session({int cap = 4}) =>
        RecordingSession(format: pcm16(), ringCapacityFrames: cap);

    test('invalid transitions throw StateError', () {
      final s = session();
      expect(() {
        s.ingest(Uint8List(2));
      }, throwsStateError);
      expect(s.stop, throwsStateError);
      s.start();
      expect(s.start, throwsStateError);
      expect(s.resume, throwsStateError);
      s.stop();
      expect(() {
        s.ingest(Uint8List(2));
      }, throwsStateError);
    });

    test('drained frames carry absolute positions; gap event on overflow', () {
      final s = session(cap: 4);
      s.start();
      s.ingest(seqBytes(0, 8)); // 4 int16 frames: positions 0..4
      final first = s.drain(maxFrames: 2);
      expect(first.single.startPosition, 0);
      expect(first.single.sampleCount, 2);
      // Write 4 more frames (positions 4..8): unread 2 old + 4 new = 6 > cap 4
      // -> oldest 2 unread (positions 2,3) lost.
      s.ingest(seqBytes(8, 8));
      final gaps = s.events.whereType<GapDetected>().toList();
      expect(gaps, hasLength(1));
      expect(gaps.single.lostFrames, 2);
      expect(gaps.single.atPosition, 2);
      final rest = s.drain(maxFrames: 10);
      expect(rest.single.startPosition, 4,
          reason: 'position jumps over the lost frames');
      final stats = s.stop();
      expect(stats.framesDelivered, 6);
      expect(stats.framesLost, 2);
      expect(s.events.last, isA<RecordingStopped>());
    });

    test('interrupt/resume and format change discard + reset', () {
      final s = session(cap: 16);
      s.start();
      s.ingest(seqBytes(0, 8)); // 4 frames buffered, unread
      s.interrupt('routeChange');
      expect(s.state, RecordingSessionState.interrupted);
      // Drain is allowed while interrupted (flush buffered audio).
      expect(s.drain(maxFrames: 2).single.sampleCount, 2);
      s.applyFormatChange(pcm16(rate: 48000, rev: 2));
      final types = s.events.map((e) => e.runtimeType).toList();
      expect(
          types,
          containsAll(<Type>[
            RecordingStarted,
            RecordingInterrupted,
            GapDetected,
            FormatChanged,
          ]));
      final gap = s.events.whereType<GapDetected>().single;
      expect(gap.reason, GapReason.formatChangeDiscard);
      expect(gap.lostFrames, 2, reason: '2 buffered frames discarded');
      s.resume();
      s.ingest(seqBytes(0, 4));
      final frames = s.drain(maxFrames: 10);
      expect(frames.single.startPosition, 0,
          reason: 'positions restart under the new clock');
      expect(frames.single.format.sampleRate, 48000);
      expect(frames.single.format.formatRevision, 2);
      s.stop();
    });

    test('format change only valid while interrupted', () {
      final s = session();
      s.start();
      expect(() => s.applyFormatChange(pcm16(rev: 2)), throwsStateError);
    });
  });

  group('review regressions: pending/reporting semantics', () {
    test('drain(0) does not consume a pending loss report', () {
      final ring = PcmRingBuffer(capacityFrames: 2, bytesPerFrame: 1);
      ring.write(seqBytes(0, 4)); // loses first 2
      final zero = ring.drain(0);
      expect(zero.lostFramesSinceLastRead, 0,
          reason: 'zero-frame drain reports nothing and preserves pending');
      final real = ring.drain(2);
      expect(real.lostFramesSinceLastRead, 2);
      expect(real.startPosition, 2);
    });

    test('resetPositions clears pending loss (new epoch starts clean)', () {
      final ring = PcmRingBuffer(capacityFrames: 4, bytesPerFrame: 1);
      ring.write(seqBytes(0, 6)); // loses 2, pending=2, buffered 4
      final discarded = ring.resetPositions();
      expect(discarded, 4);
      ring.write(seqBytes(10, 2));
      final drained = ring.drain(2);
      expect(drained.startPosition, 0);
      expect(drained.lostFramesSinceLastRead, 0,
          reason: 'old-epoch loss must not leak into the new epoch');
      expect(drained.bytes, [10, 11]);
    });

    test('stop with buffered audio reports a gap, never silent', () {
      final s = RecordingSession(format: pcm16(), ringCapacityFrames: 16);
      s.start();
      s.ingest(seqBytes(0, 8)); // 4 frames, never drained
      final stats = s.stop();
      expect(stats.framesLost, 4);
      expect(stats.gapCount, 1);
      final gap = s.events.whereType<GapDetected>().single;
      expect(gap.reason, GapReason.stoppedWithBufferedData);
      expect(gap.lostFrames, 4);
    });

    test('stats are cumulative across format changes; epoch positions restart',
        () {
      final s = RecordingSession(format: pcm16(), ringCapacityFrames: 16);
      s.start();
      s.ingest(seqBytes(0, 8)); // 4 written
      s.drain(maxFrames: 2); // 2 delivered, 2 buffered
      s.interrupt('route');
      s.applyFormatChange(pcm16(rate: 48000, rev: 2)); // discards 2
      s.resume();
      s.ingest(seqBytes(0, 4)); // 2 more written (new epoch)
      final frames = s.drain(maxFrames: 10);
      expect(frames.single.startPosition, 0);
      final stats = s.stop();
      expect(stats.framesWritten, 6, reason: 'cumulative across epochs');
      expect(stats.framesDelivered, 4);
      expect(stats.framesLost, 2,
          reason: 'format-change discard counted cumulative');
    });

    test('format change requires same streamId and greater revision', () {
      final s = RecordingSession(format: pcm16(rev: 2), ringCapacityFrames: 4);
      s.start();
      s.interrupt('x');
      expect(() {
        s.applyFormatChange(pcm16(rev: 2));
      }, throwsA(isA<FormatMismatchError>()));
      expect(() {
        s.applyFormatChange(pcm16(rev: 1));
      }, throwsA(isA<FormatMismatchError>()));
      final otherStream = AudioFormat(
          sampleRate: 16000,
          channelCount: 1,
          sampleFormat: SampleFormat.pcmInt16,
          streamId: 'other',
          formatRevision: 3);
      expect(() {
        s.applyFormatChange(otherStream);
      }, throwsA(isA<FormatMismatchError>()));
      s.applyFormatChange(pcm16(rev: 3)); // valid
      expect(s.format.formatRevision, 3);
    });
  });
}
