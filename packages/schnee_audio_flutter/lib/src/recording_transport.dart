/// Recording transport contract for the Flutter package.
///
/// The transport owns the platform audio path (capture + native
/// buffering). It deliberately knows nothing about drain *modes*:
/// whether bytes arrive via FFI ring or Platform Channel is an
/// implementation choice behind this interface (ADR-009), and the
/// caller only sees PCM bytes with absolute positions plus
/// structured loss/pressure events.
///
/// Composition with core RecordingSession (the only supported
/// wiring): configure the session with
/// `TransportFormat.toCoreAudioFormat()`, then per drain, in order:
/// `reportNativeLoss(lost, reason)` (when lost > 0) and then
/// `ingest(bytes)`. TransportGapEvent is a NOTIFICATION ONLY —
/// accounting authority is the drain result; feeding gap events
/// into reportNativeLoss as well would double-count.
///
/// There is deliberately NO integration facade in this package:
/// apps compose transport + core RecordingSession themselves.
/// A facade would duplicate session state (format epochs, holes,
/// stats) that already lives in core, and would hide the
/// transport boundary this contract exists to expose.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

/// Actual capture format negotiated at start (may differ from the
/// request when hardware constraints apply; never silently assume).
class TransportFormat {
  final int sampleRate;
  final int channels;

  /// Bytes per sample frame of drained PCM (e.g. 2 for mono PCM16,
  /// 4 for stereo PCM16). Draining with any other value corrupts
  /// framing, so transports must report the real negotiated value.
  final int bytesPerFrame;

  /// Stream identity for the core clock (see core AudioFormat).
  final String streamId;

  /// Format revision of this negotiated format.
  final int formatRevision;

  /// Wire encoding name ('pcm16' today; unknown names fail
  /// [toCoreAudioFormat]).
  final String encoding;

  const TransportFormat._({
    required this.sampleRate,
    required this.channels,
    required this.bytesPerFrame,
    required this.streamId,
    required this.formatRevision,
    required this.encoding,
  });

  /// Validated construction: non-positive rate/channels/framing or
  /// blank stream identity from a native side is a contract
  /// violation, surfaced as [ArgumentError] instead of being
  /// transported into framing corruption downstream.
  factory TransportFormat({
    required int sampleRate,
    required int channels,
    required int bytesPerFrame,
    String streamId = 'default',
    int formatRevision = 0,
    String encoding = 'pcm16',
  }) {
    if (sampleRate <= 0) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'must be > 0');
    }
    if (channels < 1) {
      throw ArgumentError.value(channels, 'channels', 'must be >= 1');
    }
    if (bytesPerFrame < 1) {
      throw ArgumentError.value(bytesPerFrame, 'bytesPerFrame', 'must be >= 1');
    }
    if (streamId.trim().isEmpty) {
      throw ArgumentError.value(streamId, 'streamId', 'must not be blank');
    }
    if (formatRevision < 0) {
      throw ArgumentError.value(
          formatRevision, 'formatRevision', 'must be >= 0');
    }
    // Framing consistency per encoding: bytesPerFrame must equal
    // channels * bytesPerElement for the negotiated format.
    final expected = switch (encoding) {
      'pcm16' => channels * 2,
      'pcm24' => channels * 3,
      'float32' => channels * 4,
      _ => -1,
    };
    if (expected < 0) {
      throw ArgumentError.value(
          encoding, 'encoding', 'unsupported transport encoding');
    }
    if (bytesPerFrame != expected) {
      throw ArgumentError.value(
          bytesPerFrame,
          'bytesPerFrame',
          'framing mismatch: encoding=$encoding channels=$channels '
              'expects $expected');
    }
    return TransportFormat._(
      sampleRate: sampleRate,
      channels: channels,
      bytesPerFrame: bytesPerFrame,
      streamId: streamId,
      formatRevision: formatRevision,
      encoding: encoding,
    );
  }

  /// Converts to the core AudioFormat this transport's bytes must
  /// be ingested under (see library doc for the compose order).
  AudioFormat toCoreAudioFormat() {
    final SampleFormat fmt;
    switch (encoding) {
      case 'pcm16':
        fmt = SampleFormat.pcmInt16;
        break;
      case 'pcm24':
        fmt = SampleFormat.pcmInt24;
        break;
      case 'float32':
        fmt = SampleFormat.pcmFloat32;
        break;
      default:
        throw ArgumentError.value(
            encoding, 'encoding', 'unsupported transport encoding');
    }
    return AudioFormat(
      sampleRate: sampleRate,
      channelCount: channels,
      sampleFormat: fmt,
      streamId: streamId,
      formatRevision: formatRevision,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TransportFormat &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.bytesPerFrame == bytesPerFrame &&
      other.streamId == streamId &&
      other.formatRevision == formatRevision &&
      other.encoding == encoding;

  @override
  int get hashCode => Object.hash(
      sampleRate, channels, bytesPerFrame, streamId, formatRevision, encoding);

  @override
  String toString() =>
      'TransportFormat(sampleRate: $sampleRate, channels: $channels, '
      'bytesPerFrame: $bytesPerFrame)';
}

/// One drain: owned PCM bytes + absolute start + loss since last drain.
class TransportDrain {
  final Uint8List bytes;

  /// Absolute source position of bytes[0]'s frame.
  final int startPosition;

  /// Frames lost since the previous drain (notification-level; the
  /// drain result is the accounting authority, exactly like core).
  final int lostFrames;

  /// Session generation this drain belongs to (increments on every
  /// successful start; drains after stop belong to no generation
  /// and must not be ingested into a session account).
  final int generation;

  const TransportDrain({
    required this.bytes,
    required this.startPosition,
    required this.lostFrames,
    this.generation = 0,
  });

  /// Delivered frame count for [bytesPerFrame]; trailing partial
  /// bytes (should not occur with correct framing) are truncated.
  /// Throws on non-positive framing instead of masking a
  /// configuration error as zero frames.
  int framesDelivered(int bytesPerFrame) {
    if (bytesPerFrame <= 0) {
      throw ArgumentError.value(bytesPerFrame, 'bytesPerFrame', 'must be >= 1');
    }
    return bytes.length ~/ bytesPerFrame;
  }
}

/// Stop statistics reported by the transport.
class TransportStats {
  final int framesWritten;
  final int framesLost;
  const TransportStats({required this.framesWritten, required this.framesLost});
}

/// Pressure level reported by the OS (maps to core ResourcePressure
/// names: normal/degraded/critical).
enum TransportPressure { normal, degraded, critical }

/// Structured transport event. Missing audio / pressure is never
/// hidden: gaps arrive as events AND as position jumps in drains.
sealed class TransportEvent {
  const TransportEvent();
}

/// Frames were lost in the native path (overflow/drop).
final class TransportGapEvent extends TransportEvent {
  final int lostFrames;
  final String reason;
  const TransportGapEvent({required this.lostFrames, required this.reason});
}

/// OS memory pressure changed (Android onTrimMemory / iOS warning).
final class TransportMemoryPressureEvent extends TransportEvent {
  final TransportPressure level;
  const TransportMemoryPressureEvent(this.level);
}

/// Capture failed to start/run (device unavailable, permission, ...).
final class TransportErrorEvent extends TransportEvent {
  final String reason;
  const TransportErrorEvent(this.reason);
}

/// Parses one native event map (the wire format proven by the
/// recording PoC) into a typed event. Unknown types become
/// [TransportErrorEvent] with the raw type preserved in reason —
/// never silently dropped.
TransportEvent transportEventFromMap(Object? raw) {
  if (raw is Map) {
    final type = raw['type']?.toString() ?? 'unknown';
    int? asInt(Object? v) {
      if (v is int) return v;
      if (v is double && v == v.roundToDouble()) return v.toInt();
      return null;
    }

    switch (type) {
      case 'gap':
        final lost = asInt(raw['lostFrames']);
        if (lost == null || lost < 0) {
          return const TransportErrorEvent('malformed:gap');
        }
        return TransportGapEvent(
          lostFrames: lost,
          reason: raw['reason']?.toString() ?? 'unknown',
        );
      case 'memoryPressure':
        final levelName = raw['level']?.toString();
        final level = TransportPressure.values
            .where((p) => p.name == levelName)
            .firstOrNull;
        if (level == null) {
          return const TransportErrorEvent('malformed:memoryPressure');
        }
        return TransportMemoryPressureEvent(level);
      case 'error':
        return TransportErrorEvent(raw['reason']?.toString() ?? 'error');
      default:
        return TransportErrorEvent('unknown:$type');
    }
  }
  return const TransportErrorEvent('malformed');
}

/// Bounds the GAP-event backlog when the downstream listener is
/// slow or paused: beyond [maxBuffered] queued events, the oldest
/// [TransportGapEvent] is dropped (gap events are notifications —
/// accounting authority is drains — so dropping them never loses
/// accounting), counted via [droppedGapCount]/[onDropGap].
/// Pressure/error events are never dropped by this transformer,
/// so a pressure-only flood can exceed the cap by design (the bound
/// applies to the droppable gap backlog).
/// Trimming runs at enqueue time (also while paused); this is
/// best-effort backpressure inside this transformer only:
/// upstream broadcast sources may buffer or drop independently
/// while paused, which is outside this bound.
class BoundedEventTransformer
    extends StreamTransformerBase<Object?, TransportEvent> {
  final int maxBuffered;
  final void Function()? onDropGap;
  int droppedGapCount = 0;

  BoundedEventTransformer({this.maxBuffered = 256, this.onDropGap}) {
    if (maxBuffered < 1) {
      throw ArgumentError.value(maxBuffered, 'maxBuffered', 'must be >= 1');
    }
  }

  @override
  Stream<TransportEvent> bind(Stream<dynamic> stream) {
    final queue = <TransportEvent>[];
    late StreamController<TransportEvent> controller;
    StreamSubscription<dynamic>? sub;
    var paused = false;

    void trim() {
      while (queue.length > maxBuffered) {
        final idx = queue.indexWhere((e) => e is TransportGapEvent);
        if (idx < 0) break;
        queue.removeAt(idx);
        droppedGapCount++;
        onDropGap?.call();
      }
    }

    void pump() {
      trim();
      while (!paused && queue.isNotEmpty) {
        controller.add(queue.removeAt(0));
      }
    }

    controller = StreamController<TransportEvent>(
      onListen: () {
        sub = stream.listen(
          (raw) {
            queue.add(transportEventFromMap(raw));
            trim(); // bound applies even while downstream is paused
            pump();
          },
          onError: controller.addError,
          onDone: () {
            // Flush queued events even if downstream is paused:
            // close() would otherwise silently discard them.
            paused = false;
            pump();
            controller.close();
          },
        );
      },
      onPause: () {
        // NOTE: upstream is deliberately NOT paused. Pausing it
        // would shift buffering into the (unbounded) upstream
        // controller; keeping delivery into this transformer's
        // queue is what makes the cap effective for slow/paused
        // downstreams. Broadcast upstreams may still drop at the
        // source while paused — outside this bound.
        paused = true;
      },
      onResume: () {
        paused = false;
        pump();
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }
}

/// Platform capture transport contract.
///
/// Concurrency: start/stop/drain calls on one transport instance
/// are serialized by implementations (a stop waits for an in-flight
/// drain; concurrent starts share one native start). Generations:
/// each successful start increments [generation]; drains carry the
/// generation they belong to so stale results after stop/restart
/// are detectable by callers.
abstract interface class RecordingTransport {
  /// Current session generation (0 before the first start).
  int get generation;

  /// Starts capture at the requested format; returns the ACTUAL
  /// negotiated format. Calling start while running returns the
  /// current format (idempotent, native-side behavior).
  Future<TransportFormat> start({
    required int sampleRate,
    required int channels,
  });

  /// Stops capture and returns final native statistics.
  Future<TransportStats> stop();

  /// Drains up to [maxFrames] frames. [maxFrames] must be > 0.
  Future<TransportDrain> drain({required int maxFrames});

  /// Structured events (gaps, memory pressure, errors).
  Stream<TransportEvent> get events;

  /// OS thermal status name when available ('nominal', 'fair',
  /// 'serious', 'critical', ...), else 'unavailable'. Diagnostic
  /// only; never gates recording by itself.
  Future<String> thermalStatus();
}
