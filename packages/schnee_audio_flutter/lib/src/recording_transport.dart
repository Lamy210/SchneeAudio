/// Recording transport contract for the Flutter package.
///
/// The transport owns the platform audio path (capture + native
/// buffering). It deliberately knows nothing about drain *modes*:
/// whether bytes arrive via FFI ring or Platform Channel is an
/// implementation choice behind this interface (ADR-009), and the
/// caller only sees PCM bytes with absolute positions plus
/// structured loss/pressure events — the same shapes the core
/// RecordingSession consumes, so no second accounting model exists.
///
/// There is deliberately NO integration facade in this package:
/// apps compose transport + core RecordingSession themselves.
/// A facade would duplicate session state (format epochs, holes,
/// stats) that already lives in core, and would hide the
/// transport boundary this contract exists to expose.
library;

import 'dart:typed_data';

/// Actual capture format negotiated at start (may differ from the
/// request when hardware constraints apply; never silently assume).
class TransportFormat {
  final int sampleRate;
  final int channels;

  /// Bytes per sample frame of drained PCM (e.g. 2 for mono PCM16,
  /// 4 for stereo PCM16). Draining with any other value corrupts
  /// framing, so transports must report the real negotiated value.
  final int bytesPerFrame;

  const TransportFormat({
    required this.sampleRate,
    required this.channels,
    required this.bytesPerFrame,
  });

  @override
  bool operator ==(Object other) =>
      other is TransportFormat &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.bytesPerFrame == bytesPerFrame;

  @override
  int get hashCode => Object.hash(sampleRate, channels, bytesPerFrame);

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

  const TransportDrain({
    required this.bytes,
    required this.startPosition,
    required this.lostFrames,
  });

  int framesDelivered(int bytesPerFrame) =>
      bytesPerFrame <= 0 ? 0 : bytes.length ~/ bytesPerFrame;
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
    switch (type) {
      case 'gap':
        return TransportGapEvent(
          lostFrames: (raw['lostFrames'] as num?)?.toInt() ?? 0,
          reason: raw['reason']?.toString() ?? 'unknown',
        );
      case 'memoryPressure':
        final levelName = raw['level']?.toString() ?? 'degraded';
        return TransportMemoryPressureEvent(
          TransportPressure.values.firstWhere(
            (p) => p.name == levelName,
            orElse: () => TransportPressure.degraded,
          ),
        );
      case 'error':
        return TransportErrorEvent(raw['reason']?.toString() ?? 'error');
      default:
        return TransportErrorEvent('unknown:$type');
    }
  }
  return const TransportErrorEvent('malformed');
}

/// Platform capture transport contract.
abstract interface class RecordingTransport {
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
