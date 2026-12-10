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

  group('bounded events / native loss / recovery', () {
    test('retained events are bounded; evictions are counted', () {
      final s = RecordingSession(
          format: pcm16(), ringCapacityFrames: 4, maxRetainedEvents: 3);
      s.start(); // event 1
      for (var i = 0; i < 5; i++) {
        s.reportNativeLoss(1, GapReason.ringBufferOverflow);
      }
      expect(s.events, hasLength(3));
      expect(s.stats.eventsDropped, 3);
      expect(s.events.first, isA<GapDetected>());
      s.stop();
    });

    test('reportNativeLoss inserts a hole after buffered frames', () {
      final s = RecordingSession(format: pcm16(), ringCapacityFrames: 16);
      s.start();
      s.ingest(seqBytes(0, 8)); // ring frames at session 0..3
      s.drain(maxFrames: 2); // delivered session 0,1
      s.reportNativeLoss(3, GapReason.ringBufferOverflow);
      final gap = s.events.whereType<GapDetected>().single;
      expect(gap.lostFrames, 3);
      expect(gap.atPosition, 4,
          reason: 'hole sits after buffered frames 2,3 (session 4..6 lost)');
      s.ingest(seqBytes(100, 4)); // 2 more frames after the hole
      final frames = s.drain(maxFrames: 10);
      expect(frames, hasLength(2), reason: 'drain splits at the hole');
      expect(frames[0].startPosition, 2);
      expect(frames[0].sampleCount, 2);
      expect(frames[1].startPosition, 7,
          reason: 'post-hole frames continue after lost 4,5,6');
      expect(frames[1].sampleCount, 2);
      final stats = s.stats;
      expect(stats.framesWritten, 9); // 4 + 3 lost + 2
      expect(stats.framesLost, 3);
      expect(stats.framesDelivered, 6);
      s.stop();
    });

    test('partial drain stopping before a hole does not throw/corrupt', () {
      final s = RecordingSession(format: pcm16(), ringCapacityFrames: 64);
      s.start();
      s.ingest(seqBytes(0, 20)); // 10 frames ring 0..9
      s.reportNativeLoss(3, GapReason.ringBufferOverflow); // hole at 10
      s.ingest(seqBytes(100, 4)); // ring 10,11 -> session 13,14
      final first = s.drain(maxFrames: 3); // stops before hole
      expect(first, hasLength(1));
      expect(first.single.startPosition, 0);
      expect(first.single.sampleCount, 3);
      final rest = s.drain(maxFrames: 100);
      // remaining pre-hole 7 frames, then post-hole 2 frames
      expect(rest, hasLength(2));
      expect(rest[0].startPosition, 3);
      expect(rest[0].sampleCount, 7);
      expect(rest[1].startPosition, 13);
      expect(rest[1].sampleCount, 2);
      expect(s.stats.framesDelivered, 12);
      expect(s.stats.framesLost, 3);
      s.stop();
    });

    test('snapshot after format change restores epoch-local positions', () {
      final s = RecordingSession(format: pcm16(rev: 1), ringCapacityFrames: 64);
      s.start();
      s.ingest(seqBytes(0, 20)); // 10 frames epoch1
      s.drain(maxFrames: 10);
      s.interrupt('route');
      s.applyFormatChange(pcm16(rate: 48000, rev: 2));
      s.resume();
      s.ingest(seqBytes(0, 8)); // 4 frames epoch2
      s.drain(maxFrames: 2); // epoch2 delivered 2, buffered 2
      final snap = s.snapshot();
      final restored =
          RecordingSession.fromSnapshot(snap, ringCapacityFrames: 64);
      restored.resume();
      restored.ingest(seqBytes(50, 4));
      final frames = restored.drain(maxFrames: 10);
      expect(frames.single.startPosition, 4,
          reason: 'epoch2: delivered(0,1) + discarded(2,3) -> next at 4');
      expect(frames.single.format.formatRevision, 2);
      restored.stop();
    });

    test('forged snapshot with broken invariant is rejected', () {
      final snap = SessionSnapshot(
        format: pcm16(),
        framesWritten: -5,
        framesDelivered: 0,
        framesLost: 0,
        gapCount: 0,
        bufferedFrames: 999,
        readPosition: 0,
        nextWritePosition: 0,
      );
      expect(() => RecordingSession.fromSnapshot(snap, ringCapacityFrames: 16),
          throwsArgumentError);
    });

    test('snapshot/restore continues positions and reports buffered loss', () {
      final s = RecordingSession(format: pcm16(), ringCapacityFrames: 16);
      s.start();
      s.ingest(seqBytes(0, 16)); // 8 frames written
      s.drain(maxFrames: 3); // 3 delivered, 5 buffered
      final snap = s.snapshot();
      expect(snap.bufferedFrames, 5);
      expect(snap.framesDelivered, 3);

      final restored =
          RecordingSession.fromSnapshot(snap, ringCapacityFrames: 16);
      expect(restored.state, RecordingSessionState.interrupted);
      final gap = restored.events.whereType<GapDetected>().single;
      expect(gap.reason, GapReason.sessionRecoveryDiscard);
      expect(gap.lostFrames, 5);
      expect(gap.atPosition, 3);
      restored.resume();
      restored.ingest(seqBytes(100, 4)); // 2 frames
      final frames = restored.drain(maxFrames: 10);
      expect(frames.single.startPosition, 8,
          reason: 'delivered(3) + lost(5) continue the same clock');
      expect(restored.stats.framesDelivered, 5);
      expect(restored.stats.framesLost, 5);
      restored.stop();
    });

    test('snapshot invalid in idle/stopped states', () {
      final s = RecordingSession(format: pcm16(), ringCapacityFrames: 4);
      expect(s.snapshot, throwsStateError);
      s.start();
      s.stop();
      expect(s.snapshot, throwsStateError);
    });
  });

  test('snapshot with pending hole restores positions correctly', () {
    final s = RecordingSession(format: pcm16(), ringCapacityFrames: 16);
    s.start();
    s.ingest(seqBytes(0, 8)); // session 0..3 buffered
    s.drain(maxFrames: 2); // delivered 0,1; buffered 2,3
    s.reportNativeLoss(3, GapReason.ringBufferOverflow); // hole 4..6
    final snap = s.snapshot();
    expect(snap.readPosition, 2);
    expect(snap.nextWritePosition, 7);
    final restored =
        RecordingSession.fromSnapshot(snap, ringCapacityFrames: 16);
    final gap = restored.events.whereType<GapDetected>().single;
    expect(gap.atPosition, 2, reason: 'buffered frames start at 2');
    expect(gap.lostFrames, 2);
    restored.resume();
    restored.ingest(seqBytes(100, 4)); // 2 frames -> session 7,8
    final frames = restored.drain(maxFrames: 10);
    expect(frames.single.startPosition, 7);
    expect(frames.single.sampleCount, 2);
    restored.stop();
  });
}
