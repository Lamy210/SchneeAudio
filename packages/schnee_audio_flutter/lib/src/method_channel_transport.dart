/// MethodChannel implementation of [RecordingTransport].
///
/// Wire contract (proven by poc/flutter_recording_poc):
/// - Control channel `schnee_audio_flutter/recording`:
///   `start {sampleRate, channels} -> {sampleRate, channels, bytesPerFrame}`,
///   `stop -> {framesWritten, framesLost}`,
///   `drainPcm {maxBytes} -> {bytes, lostFrames, startPosition}`,
///   `getThermalStatus -> String`.
/// - Event channel `schnee_audio_flutter/recording_events`:
///   maps parsed by [transportEventFromMap].
///
/// The native side does not exist yet (ADR-009 gate); this class is
/// the Dart half of the contract and is unit-tested with a mock
/// binary messenger. Until a native implementation lands, calls
/// fail with MissingPluginException — callers must surface that,
/// never fall back silently.
library;

import 'package:flutter/services.dart';

import 'recording_transport.dart';

class MethodChannelRecordingTransport implements RecordingTransport {
  final MethodChannel _control;
  final EventChannel _events;
  int? _bytesPerFrame;

  MethodChannelRecordingTransport({
    MethodChannel control =
        const MethodChannel('schnee_audio_flutter/recording'),
    EventChannel events =
        const EventChannel('schnee_audio_flutter/recording_events'),
  })  : _control = control,
        _events = events;

  @override
  Future<TransportFormat> start({
    required int sampleRate,
    required int channels,
  }) async {
    if (sampleRate <= 0 || channels <= 0) {
      throw ArgumentError('sampleRate/channels must be positive');
    }
    final result = await _control.invokeMapMethod<Object?, Object?>('start', {
      'sampleRate': sampleRate,
      'channels': channels,
    });
    if (result == null) {
      throw StateError('native start returned null');
    }
    final ch = (result['channels'] as num?)?.toInt() ?? channels;
    // Prefer the native-reported framing; PCM16 fallback only when
    // the native side omits it (documented, never for FFI rings
    // whose downmix changes framing — those must report it).
    // streamId/formatRevision/encoding are taken from the native
    // reply when present so results bind to the correct clock.
    final bpf = (result['bytesPerFrame'] as num?)?.toInt() ?? ch * 2;
    final format = TransportFormat(
      sampleRate: (result['sampleRate'] as num?)?.toInt() ?? sampleRate,
      channels: ch,
      bytesPerFrame: bpf,
      streamId: result['streamId']?.toString() ?? 'default',
      formatRevision: (result['formatRevision'] as num?)?.toInt() ?? 0,
      encoding: result['encoding']?.toString() ?? 'pcm16',
    );
    _bytesPerFrame = format.bytesPerFrame;
    return format;
  }

  @override
  Future<TransportStats> stop() async {
    final result = await _control.invokeMapMethod<Object?, Object?>('stop');
    _bytesPerFrame = null; // negotiated framing no longer valid
    if (result == null) {
      throw StateError('native stop returned null');
    }
    return TransportStats(
      framesWritten: (result['framesWritten'] as num?)?.toInt() ?? 0,
      framesLost: (result['framesLost'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<TransportDrain> drain({required int maxFrames}) async {
    if (maxFrames <= 0) {
      throw ArgumentError.value(maxFrames, 'maxFrames', 'must be > 0');
    }
    final bpf = _bytesPerFrame;
    if (bpf == null) {
      throw StateError('drain() requires a prior start() that '
          'negotiated bytesPerFrame');
    }
    if (maxFrames > (1 << 31) ~/ bpf) {
      throw ArgumentError.value(
          maxFrames, 'maxFrames', 'maxFrames * bytesPerFrame overflows');
    }
    final result = await _control.invokeMapMethod<Object?, Object?>(
      'drainPcm',
      {'maxBytes': maxFrames * bpf},
    );
    if (result == null) {
      throw StateError('native drain returned null');
    }
    final bytes = result['bytes'];
    if (bytes is! Uint8List) {
      throw StateError('native drain bytes missing/not Uint8List');
    }
    final startPos = (result['startPosition'] as num?)?.toInt();
    if (startPos == null) {
      throw StateError('native drain startPosition missing');
    }
    return TransportDrain(
      bytes: bytes,
      startPosition: startPos,
      lostFrames: (result['lostFrames'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Stream<TransportEvent> get events =>
      _events.receiveBroadcastStream().map(transportEventFromMap);

  /// Diagnostic only: returns 'unavailable' when the plugin is
  /// absent (by design — contrast with recording calls, which throw
  /// MissingPluginException until a native implementation lands).
  @override
  Future<String> thermalStatus() async {
    try {
      return await _control.invokeMethod<String>('getThermalStatus') ??
          'unavailable';
    } on MissingPluginException {
      return 'unavailable';
    }
  }
}
