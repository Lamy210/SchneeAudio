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
    final bpf = (result['bytesPerFrame'] as num?)?.toInt() ?? ch * 2;
    _bytesPerFrame = bpf;
    return TransportFormat(
      sampleRate: (result['sampleRate'] as num?)?.toInt() ?? sampleRate,
      channels: ch,
      bytesPerFrame: bpf,
    );
  }

  @override
  Future<TransportStats> stop() async {
    final result = await _control.invokeMapMethod<Object?, Object?>('stop');
    return TransportStats(
      framesWritten: (result?['framesWritten'] as num?)?.toInt() ?? 0,
      framesLost: (result?['framesLost'] as num?)?.toInt() ?? 0,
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
    final result = await _control.invokeMapMethod<Object?, Object?>(
      'drainPcm',
      {'maxBytes': maxFrames * bpf},
    );
    final bytes = result?['bytes'];
    return TransportDrain(
      bytes: bytes is Uint8List ? bytes : Uint8List(0),
      startPosition: (result?['startPosition'] as num?)?.toInt() ?? 0,
      lostFrames: (result?['lostFrames'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Stream<TransportEvent> get events =>
      _events.receiveBroadcastStream().map(transportEventFromMap);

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
