/// Connection-independent recording session state machine (Lane 3).
///
/// This models the Dart-side consumer contract that any capture
/// transport must satisfy (native ring + FFI hybrid, Platform Channel,
/// or a PoC harness feeding [ingest] directly):
/// - lifecycle idle -> recording <-> interrupted -> stopped,
///   with format changes only while interrupted;
/// - every interruption, device/format change, and loss is emitted as
///   a structured [RecordingEvent] — missing audio is never hidden;
/// - drained [AudioFrame]s carry absolute source positions, so a gap
///   after overflow is visible as a position jump plus a GapDetected
///   event (the lost audio itself is not recoverable and not claimed).
///
/// In production the realtime callback stays in Native code (ADR-009);
/// this class runs on the consumer side only.
library;

import 'dart:typed_data';

import '../contracts.dart';
import 'ring_buffer.dart';

/// Lifecycle states of a [RecordingSession].
enum RecordingSessionState { idle, recording, interrupted, stopped }

/// Structured session events. Sealed: consumers handle every kind.
sealed class RecordingEvent {
  const RecordingEvent();
}

/// Recording started with [format].
final class RecordingStarted extends RecordingEvent {
  final AudioFormat format;
  const RecordingStarted(this.format);
}

/// Format changed while interrupted (device change etc.).
/// Positions restart at 0 under the new format/clock.
final class FormatChanged extends RecordingEvent {
  final AudioFormat newFormat;
  const FormatChanged(this.newFormat);
}

/// Why audio was lost.
enum GapReason {
  /// Ring overflow (unread data overwritten).
  ringBufferOverflow,

  /// Buffered audio discarded on format change.
  formatChangeDiscard,

  /// Buffered audio remaining when the session was stopped.
  stoppedWithBufferedData,

  /// Buffered audio lost across a snapshot/restore recovery.
  sessionRecoveryDiscard,
}

/// Audio was lost (ring overflow, format-change discard, or leftover
/// buffered audio at stop).
/// [atPosition] is the epoch-local absolute position from which
/// audio is missing.
final class GapDetected extends RecordingEvent {
  final int lostFrames;
  final int atPosition;
  final GapReason reason;
  const GapDetected(this.lostFrames, this.atPosition, this.reason);
}

/// Recording was interrupted (OS interruption, route change...).
final class RecordingInterrupted extends RecordingEvent {
  final String reason;
  const RecordingInterrupted(this.reason);
}

/// Recording resumed after interruption.
final class RecordingResumed extends RecordingEvent {
  const RecordingResumed();
}

/// Recording stopped; [stats] are final counters.
final class RecordingStopped extends RecordingEvent {
  final RecordingStats stats;
  const RecordingStopped(this.stats);
}

/// Cumulative session counters across ALL format epochs (never reset
/// by a format change; positions restart per epoch, counters do not).
class RecordingStats {
  final int framesWritten;
  final int framesDelivered;
  final int framesLost;
  final int gapCount;

  /// Events evicted from the bounded retained-events buffer.
  final int eventsDropped;

  const RecordingStats({
    required this.framesWritten,
    required this.framesDelivered,
    required this.framesLost,
    required this.gapCount,
    this.eventsDropped = 0,
  });

  @override
  String toString() => 'RecordingStats(written=$framesWritten, '
      'delivered=$framesDelivered, lost=$framesLost, gaps=$gapCount, '
      'eventsDropped=$eventsDropped)';
}

/// Point-in-time recovery snapshot of a [RecordingSession].
///
/// Buffered (undrained) audio does not survive a restore: it is
/// reported as a [GapReason.sessionRecoveryDiscard] gap on restore.
class SessionSnapshot {
  final AudioFormat format;
  final int framesWritten;
  final int framesDelivered;
  final int framesLost;
  final int gapCount;
  final int eventsDropped;
  final int bufferedFrames;

  /// Epoch bases at snapshot time (delivered/lost counters at the
  /// last format change), so position continuity survives restore
  /// even after format changes.
  final int epochDeliveredBase;
  final int epochLostBase;

  /// Session-epoch position of the next unread (buffered) frame at
  /// snapshot time (gap attribution on restore). Cumulative counters
  /// alone cannot express it when native-loss holes are pending
  /// ahead of the read head.
  final int readPosition;

  /// Session-epoch position the next ingested frame will occupy
  /// (after buffered + pending-hole frames). Becomes the restored
  /// ring offset so positions continue seamlessly.
  final int nextWritePosition;

  const SessionSnapshot({
    required this.format,
    required this.framesWritten,
    required this.framesDelivered,
    required this.framesLost,
    required this.gapCount,
    this.eventsDropped = 0,
    required this.bufferedFrames,
    this.epochDeliveredBase = 0,
    this.epochLostBase = 0,
    required this.readPosition,
    required this.nextWritePosition,
  });
}

/// Consumer-side recording session over a [PcmRingBuffer].
class RecordingSession {
  AudioFormat _format;
  PcmRingBuffer _ring;
  RecordingSessionState _state = RecordingSessionState.idle;
  final List<RecordingEvent> _events = [];

  int _framesWritten = 0;
  int _framesDelivered = 0;
  int _framesLost = 0;
  int _gapCount = 0;
  int _eventsDropped = 0;
  final int _maxRetainedEvents;
  // Epoch bases: delivered/lost counters at the last format change,
  // so epoch-local positions can be derived from cumulative counters.
  int _epochDeliveredBase = 0;
  int _epochLostBase = 0;
  // Session position corresponding to ring-local position 0. Non-zero
  // after a snapshot restore (same clock continues); 0 for a fresh
  // session and after a format change (new clock).
  int _ringEpochOffset = 0;

  /// Native-loss holes in ring coordinates: frames lost inside the
  /// transport after [ringPos] ring frames had been ingested. Session
  /// positions after a hole jump by its lost count; buffered frames
  /// before the hole keep their positions.
  final List<({int ringPos, int lost})> _holes = [];
  int _prunedHoleLost = 0;

  /// Session-epoch position corresponding to a ring-local position.
  int _sessionPosForRingPos(int ringPos) {
    var pos = _ringEpochOffset + ringPos + _prunedHoleLost;
    for (final h in _holes) {
      if (h.ringPos <= ringPos) pos += h.lost;
    }
    return pos;
  }

  factory RecordingSession({
    required AudioFormat format,
    required int ringCapacityFrames,
    int maxRetainedEvents = 1024,
  }) {
    if (maxRetainedEvents <= 0) {
      throw ArgumentError.value(
          maxRetainedEvents, 'maxRetainedEvents', 'must be positive');
    }
    final bytesPerFrame =
        format.channelCount * bytesPerSample(format.sampleFormat);
    return RecordingSession._(
      format,
      PcmRingBuffer(
          capacityFrames: ringCapacityFrames, bytesPerFrame: bytesPerFrame),
      maxRetainedEvents,
    );
  }

  /// Restores a session from [snapshot] in the interrupted state
  /// (call [resume] to continue). Counters and positions continue
  /// from the snapshot; audio buffered at snapshot time is reported
  /// lost via [GapReason.sessionRecoveryDiscard] if any.
  factory RecordingSession.fromSnapshot(
    SessionSnapshot snapshot, {
    required int ringCapacityFrames,
    int maxRetainedEvents = 1024,
  }) {
    // Validate snapshot invariants (a hand-forged snapshot must not
    // resurrect a nonsensical session).
    if (snapshot.framesWritten < 0 ||
        snapshot.framesDelivered < 0 ||
        snapshot.framesLost < 0 ||
        snapshot.gapCount < 0 ||
        snapshot.eventsDropped < 0 ||
        snapshot.bufferedFrames < 0 ||
        snapshot.epochDeliveredBase < 0 ||
        snapshot.epochLostBase < 0) {
      throw ArgumentError('snapshot counters must be non-negative');
    }
    if (snapshot.framesWritten !=
        snapshot.framesDelivered +
            snapshot.framesLost +
            snapshot.bufferedFrames) {
      throw ArgumentError('snapshot invariant violated: written '
          '(${snapshot.framesWritten}) != delivered '
          '(${snapshot.framesDelivered}) + lost (${snapshot.framesLost}) '
          '+ buffered (${snapshot.bufferedFrames})');
    }
    if (snapshot.epochDeliveredBase > snapshot.framesDelivered ||
        snapshot.epochLostBase > snapshot.framesLost) {
      throw ArgumentError('snapshot epoch bases exceed counters');
    }
    if (snapshot.readPosition < 0 || snapshot.nextWritePosition < 0) {
      throw ArgumentError('snapshot positions must be non-negative');
    }
    // Position ordering: read must not run ahead of the next write,
    // and the buffered span must fit inside [read, nextWrite).
    // NOTE: pending holes ahead of readPosition are not recorded in
    // the snapshot, so this is a necessary (not sufficient) check;
    // buffered frames are discarded as sessionRecoveryDiscard on
    // restore, never resurrected.
    if (snapshot.readPosition > snapshot.nextWritePosition ||
        snapshot.nextWritePosition - snapshot.readPosition <
            snapshot.bufferedFrames) {
      throw ArgumentError('snapshot positions inconsistent: '
          'read=${snapshot.readPosition} nextWrite='
          '${snapshot.nextWritePosition} buffered='
          '${snapshot.bufferedFrames}');
    }
    final session = RecordingSession(
      format: snapshot.format,
      ringCapacityFrames: ringCapacityFrames,
      maxRetainedEvents: maxRetainedEvents,
    );
    session._epochDeliveredBase = snapshot.epochDeliveredBase;
    session._epochLostBase = snapshot.epochLostBase;
    session._framesWritten = snapshot.framesWritten;
    session._framesDelivered = snapshot.framesDelivered;
    session._framesLost = snapshot.framesLost;
    session._gapCount = snapshot.gapCount;
    session._eventsDropped = snapshot.eventsDropped;
    session._state = RecordingSessionState.interrupted;
    if (snapshot.bufferedFrames > 0) {
      final atPosition = snapshot.readPosition;
      session._framesLost += snapshot.bufferedFrames;
      session._gapCount++;
      session._addEvent(GapDetected(snapshot.bufferedFrames, atPosition,
          GapReason.sessionRecoveryDiscard));
    }
    session._ringEpochOffset = snapshot.nextWritePosition;
    session._addEvent(const RecordingInterrupted('sessionRecovery'));
    return session;
  }

  RecordingSession._(this._format, this._ring, this._maxRetainedEvents);

  /// Bounded event retention: oldest events are evicted (counted in
  /// [RecordingStats.eventsDropped]) so a long session cannot grow
  /// memory without bound. Eviction never applies to counters.
  void _addEvent(RecordingEvent event) {
    _events.add(event);
    while (_events.length > _maxRetainedEvents) {
      _events.removeAt(0);
      _eventsDropped++;
    }
  }

  RecordingSessionState get state => _state;
  AudioFormat get format => _format;

  /// Frames currently buffered (read-only snapshot; the ring itself
  /// is never exposed, so session counters cannot be desynchronized
  /// by external reads/writes).
  int get bufferedFrames => _ring.availableFrames;
  int get ringCapacityFrames => _ring.capacityFrames;

  /// All events emitted so far, in order (unmodifiable copy).
  List<RecordingEvent> get events => List<RecordingEvent>.unmodifiable(_events);

  RecordingStats get stats => RecordingStats(
        framesWritten: _framesWritten,
        framesDelivered: _framesDelivered,
        framesLost: _framesLost,
        gapCount: _gapCount,
        eventsDropped: _eventsDropped,
      );

  void _require(RecordingSessionState expected, String operation) {
    if (_state != expected) {
      throw StateError('$operation is only valid in state $expected, '
          'current state is $_state');
    }
  }

  /// idle -> recording.
  void start() {
    _require(RecordingSessionState.idle, 'start');
    _state = RecordingSessionState.recording;
    _addEvent(RecordingStarted(_format));
  }

  /// Feeds captured PCM bytes into the ring. Called by the transport
  /// (PoC harness or platform drain), never from a realtime callback
  /// in production. Emits [GapDetected] if unread audio is lost.
  void ingest(Uint8List pcmBytes) {
    _require(RecordingSessionState.recording, 'ingest');
    final atPosition = _sessionPosForRingPos(_ring.absoluteReadFrames);
    final lost = _ring.write(pcmBytes);
    _framesWritten += pcmBytes.length ~/ _ring.bytesPerFrame;
    if (lost > 0) {
      _framesLost += lost;
      _gapCount++;
      _addEvent(GapDetected(lost, atPosition, GapReason.ringBufferOverflow));
    }
  }

  /// Drains up to [maxFrames] as AudioFrames with absolute positions.
  /// A drain spanning a native-loss hole is split into multiple
  /// frames at the hole boundary (positions jump over the loss).
  List<AudioFrame> drain({required int maxFrames}) {
    if (_state != RecordingSessionState.recording &&
        _state != RecordingSessionState.interrupted) {
      throw StateError('drain is only valid while recording or '
          'interrupted, current state is $_state');
    }
    final result = _ring.drain(maxFrames);
    if (result.bytes.isEmpty) {
      return const [];
    }
    final totalCount = result.bytes.length ~/ _ring.bytesPerFrame;
    // Prune holes already passed into the cumulative base.
    while (_holes.isNotEmpty && _holes.first.ringPos < result.startPosition) {
      _prunedHoleLost += _holes.removeAt(0).lost;
    }
    final frames = <AudioFrame>[];
    var consumed = 0;
    while (consumed < totalCount) {
      final ringPos = result.startPosition + consumed;
      ({int ringPos, int lost})? nextHole;
      for (final h in _holes) {
        if (h.ringPos > ringPos) {
          nextHole = h;
          break;
        }
      }
      // Clamp to this drain's remaining frames: a hole beyond the
      // drained chunk must not inflate the segment (partial drains
      // stop at the chunk end, possibly mid-way to the hole).
      final remaining = totalCount - consumed;
      final toHole = nextHole == null ? remaining : nextHole.ringPos - ringPos;
      final segmentCount = toHole < remaining ? toHole : remaining;
      final bpf = _ring.bytesPerFrame;
      final segmentBytes = Uint8List.fromList(result.bytes
          .sublist(consumed * bpf, (consumed + segmentCount) * bpf));
      frames.add(AudioFrame(
        format: _format,
        startPosition: _sessionPosForRingPos(ringPos),
        data: segmentBytes,
        sampleCount: segmentCount,
      ));
      consumed += segmentCount;
    }
    // Counters commit only after all frames were built successfully.
    _framesDelivered += totalCount;
    return frames;
  }

  /// recording -> interrupted (OS interruption, route change...).
  void interrupt(String reason) {
    _require(RecordingSessionState.recording, 'interrupt');
    _state = RecordingSessionState.interrupted;
    _addEvent(RecordingInterrupted(reason));
  }

  /// Changes format while interrupted (device change). Buffered audio
  /// in the old format is discarded and reported as a gap; positions
  /// restart at 0 under the new clock with a fresh ring. Cumulative
  /// [stats] counters are NOT reset (they span all epochs); only the
  /// epoch bases move. Requires the same streamId and a strictly
  /// greater formatRevision than the current format.
  void applyFormatChange(AudioFormat newFormat) {
    _require(RecordingSessionState.interrupted, 'applyFormatChange');
    if (newFormat.streamId != _format.streamId) {
      throw FormatMismatchError(
        message: 'format change must keep streamId '
            '"${_format.streamId}", got "${newFormat.streamId}"',
        streamId: newFormat.streamId,
        formatRevision: newFormat.formatRevision,
      );
    }
    if (newFormat.formatRevision <= _format.formatRevision) {
      throw FormatMismatchError(
        message: 'format change requires a greater formatRevision '
            '(${_format.formatRevision} -> ${newFormat.formatRevision})',
        streamId: newFormat.streamId,
        formatRevision: newFormat.formatRevision,
      );
    }
    final discarded = _ring.availableFrames;
    if (discarded > 0) {
      final atPosition = _sessionPosForRingPos(_ring.absoluteReadFrames);
      _framesLost += discarded;
      _gapCount++;
      _addEvent(
          GapDetected(discarded, atPosition, GapReason.formatChangeDiscard));
    }
    _format = newFormat;
    _ring = PcmRingBuffer(
      capacityFrames: _ring.capacityFrames,
      bytesPerFrame:
          newFormat.channelCount * bytesPerSample(newFormat.sampleFormat),
    );
    _epochDeliveredBase = _framesDelivered;
    _epochLostBase = _framesLost;
    _ringEpochOffset = 0;
    _holes.clear();
    _prunedHoleLost = 0;
    _addEvent(FormatChanged(newFormat));
  }

  /// interrupted -> recording.
  void resume() {
    _require(RecordingSessionState.interrupted, 'resume');
    _state = RecordingSessionState.recording;
    _addEvent(const RecordingResumed());
  }

  /// Reports audio lost inside the native transport before it could
  /// be ingested (e.g. native ring overflow).
  ///
  /// Hole semantics: the loss sits at the current end of ingested
  /// audio (after any buffered frames). Buffered frames keep their
  /// positions; frames ingested afterwards continue after the hole,
  /// and [drain] splits at the hole boundary. The gap position is
  /// the first missing frame's session position. Use exactly one
  /// loss-reporting path per lost frame (this method vs ring-overflow
  /// detection in [ingest]) to avoid double counting.
  void reportNativeLoss(int lostFrames, GapReason reason) {
    _require(RecordingSessionState.recording, 'reportNativeLoss');
    if (lostFrames <= 0) {
      throw ArgumentError.value(lostFrames, 'lostFrames', 'must be > 0');
    }
    final holeRingPos = _ring.absoluteWrittenFrames;
    final atPosition = _sessionPosForRingPos(holeRingPos);
    _holes.add((ringPos: holeRingPos, lost: lostFrames));
    _framesWritten += lostFrames;
    _framesLost += lostFrames;
    _gapCount++;
    _addEvent(GapDetected(lostFrames, atPosition, reason));
  }

  /// Captures a recovery snapshot (valid while recording/interrupted).
  SessionSnapshot snapshot() {
    if (_state != RecordingSessionState.recording &&
        _state != RecordingSessionState.interrupted) {
      throw StateError('snapshot is only valid while recording or '
          'interrupted, current state is $_state');
    }
    return SessionSnapshot(
      format: _format,
      framesWritten: _framesWritten,
      framesDelivered: _framesDelivered,
      framesLost: _framesLost,
      gapCount: _gapCount,
      eventsDropped: _eventsDropped,
      bufferedFrames: _ring.availableFrames,
      epochDeliveredBase: _epochDeliveredBase,
      epochLostBase: _epochLostBase,
      readPosition: _sessionPosForRingPos(_ring.absoluteReadFrames),
      nextWritePosition: _sessionPosForRingPos(_ring.absoluteWrittenFrames),
    );
  }

  /// recording/interrupted -> stopped. Returns final stats.
  RecordingStats stop() {
    if (_state != RecordingSessionState.recording &&
        _state != RecordingSessionState.interrupted) {
      throw StateError('stop is only valid while recording or '
          'interrupted, current state is $_state');
    }
    _state = RecordingSessionState.stopped;
    final leftover = _ring.availableFrames;
    if (leftover > 0) {
      final atPosition = _sessionPosForRingPos(_ring.absoluteReadFrames);
      _framesLost += leftover;
      _gapCount++;
      _addEvent(
          GapDetected(leftover, atPosition, GapReason.stoppedWithBufferedData));
    }
    // The RecordingStopped event itself may evict the oldest event;
    // account for that so the returned stats are not stale by one.
    var s = stats;
    if (_events.length >= _maxRetainedEvents) {
      s = RecordingStats(
        framesWritten: s.framesWritten,
        framesDelivered: s.framesDelivered,
        framesLost: s.framesLost,
        gapCount: s.gapCount,
        eventsDropped: s.eventsDropped + 1,
      );
    }
    _addEvent(RecordingStopped(s));
    return s;
  }
}
