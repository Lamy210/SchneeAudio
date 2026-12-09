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

  const RecordingStats({
    required this.framesWritten,
    required this.framesDelivered,
    required this.framesLost,
    required this.gapCount,
  });

  @override
  String toString() => 'RecordingStats(written=$framesWritten, '
      'delivered=$framesDelivered, lost=$framesLost, gaps=$gapCount)';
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
  // Epoch bases: delivered/lost counters at the last format change,
  // so epoch-local positions can be derived from cumulative counters.
  int _epochDeliveredBase = 0;
  int _epochLostBase = 0;

  factory RecordingSession({
    required AudioFormat format,
    required int ringCapacityFrames,
  }) {
    final bytesPerFrame =
        format.channelCount * bytesPerSample(format.sampleFormat);
    return RecordingSession._(
      format,
      PcmRingBuffer(
          capacityFrames: ringCapacityFrames, bytesPerFrame: bytesPerFrame),
    );
  }

  RecordingSession._(this._format, this._ring);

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
      );

  void _require(RecordingSessionState expected, String operation) {
    if (_state != expected) {
      throw StateError('$operation is only valid in state $expected, '
          'current state is $_state');
    }
  }

  /// Epoch-local absolute position of the next unread frame.
  int get _readPosition =>
      (_framesDelivered - _epochDeliveredBase) + (_framesLost - _epochLostBase);

  /// idle -> recording.
  void start() {
    _require(RecordingSessionState.idle, 'start');
    _state = RecordingSessionState.recording;
    _events.add(RecordingStarted(_format));
  }

  /// Feeds captured PCM bytes into the ring. Called by the transport
  /// (PoC harness or platform drain), never from a realtime callback
  /// in production. Emits [GapDetected] if unread audio is lost.
  void ingest(Uint8List pcmBytes) {
    _require(RecordingSessionState.recording, 'ingest');
    final atPosition = _readPosition;
    final lost = _ring.write(pcmBytes);
    _framesWritten += pcmBytes.length ~/ _ring.bytesPerFrame;
    if (lost > 0) {
      _framesLost += lost;
      _gapCount++;
      _events.add(GapDetected(lost, atPosition, GapReason.ringBufferOverflow));
    }
  }

  /// Drains up to [maxFrames] as AudioFrames with absolute positions.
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
    final count = result.bytes.length ~/ _ring.bytesPerFrame;
    _framesDelivered += count;
    return [
      AudioFrame(
        format: _format,
        startPosition: result.startPosition,
        data: result.bytes,
        sampleCount: count,
      )
    ];
  }

  /// recording -> interrupted (OS interruption, route change...).
  void interrupt(String reason) {
    _require(RecordingSessionState.recording, 'interrupt');
    _state = RecordingSessionState.interrupted;
    _events.add(RecordingInterrupted(reason));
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
      final atPosition = _readPosition;
      _framesLost += discarded;
      _gapCount++;
      _events.add(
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
    _events.add(FormatChanged(newFormat));
  }

  /// interrupted -> recording.
  void resume() {
    _require(RecordingSessionState.interrupted, 'resume');
    _state = RecordingSessionState.recording;
    _events.add(const RecordingResumed());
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
      final atPosition = _readPosition;
      _framesLost += leftover;
      _gapCount++;
      _events.add(
          GapDetected(leftover, atPosition, GapReason.stoppedWithBufferedData));
    }
    final s = stats;
    _events.add(RecordingStopped(s));
    return s;
  }
}
