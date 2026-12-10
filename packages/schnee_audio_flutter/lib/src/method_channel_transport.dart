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

import 'dart:async';

import 'package:flutter/services.dart';

import 'recording_transport.dart';

class MethodChannelRecordingTransport implements RecordingTransport {
  final MethodChannel _control;
  final EventChannel _events;
  int? _bytesPerFrame;
  int _generation = 0;
  Future<void> _chain = Future<void>.value();
  Future<TransportFormat>? _startInFlight;

  @override
  int get generation => _generation;

  /// Serializes start/stop/drain bodies (one native call at a time).
  Future<T> _serialized<T>(Future<T> Function() body) {
    final completer = Completer<T>();
    _chain = _chain.then((_) async {
      try {
        completer.complete(await body());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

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
  }) {
    if (sampleRate <= 0 || channels <= 0) {
      throw ArgumentError('sampleRate/channels must be positive');
    }
    // Concurrent starts share one native start.
    return _startInFlight ??= _serialized(() async {
      try {
        final result =
            await _control.invokeMapMethod<Object?, Object?>('start', {
          'sampleRate': sampleRate,
          'channels': channels,
        });
        if (result == null) {
          throw StateError('native start returned null');
        }
        // Required negotiated fields: absence is a native contract
        // violation, never a silent default (framing corruption
        // downstream is worse than a loud failure here).
        final rate = (result['sampleRate'] as num?)?.toInt();
        final ch = (result['channels'] as num?)?.toInt();
        final bpf = (result['bytesPerFrame'] as num?)?.toInt();
        if (rate == null || ch == null || bpf == null) {
          throw StateError('native start missing required fields '
              '(sampleRate/channels/bytesPerFrame): $result');
        }
        final encoding = result['encoding']?.toString() ?? 'pcm16';
        // Framing consistency: PCM16 framing must match the
        // negotiated channel count (downmixing natives must report
        // the actual ring channels, not the hardware channels).
        if (encoding == 'pcm16' && bpf != ch * 2) {
          throw StateError('framing mismatch: native reports '
              'channels=$ch bytesPerFrame=$bpf for pcm16');
        }
        final format = TransportFormat(
          sampleRate: rate,
          channels: ch,
          bytesPerFrame: bpf,
          streamId: result['streamId']?.toString() ?? 'default',
          formatRevision: (result['formatRevision'] as num?)?.toInt() ?? 0,
          encoding: encoding,
        );
        _bytesPerFrame = format.bytesPerFrame;
        _generation++;
        return format;
      } finally {
        _startInFlight = null;
      }
    });
  }

  @override
  Future<TransportStats> stop() async {
    return _serialized(() async {
      final result = await _control.invokeMapMethod<Object?, Object?>('stop');
      _bytesPerFrame = null; // negotiated framing no longer valid
      if (result == null) {
        throw StateError('native stop returned null');
      }
      return TransportStats(
        framesWritten: (result['framesWritten'] as num?)?.toInt() ?? 0,
        framesLost: (result['framesLost'] as num?)?.toInt() ?? 0,
      );
    });
  }

  @override
  Future<TransportDrain> drain({required int maxFrames}) {
    if (maxFrames <= 0) {
      throw ArgumentError.value(maxFrames, 'maxFrames', 'must be > 0');
    }
    return _serialized(() async {
      final bpf = _bytesPerFrame;
      final gen = _generation;
      if (bpf == null || gen == 0) {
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
      if (bytes.length % bpf != 0) {
        throw StateError('partial frame in drain: bytes=${bytes.length} '
            'bytesPerFrame=$bpf (framing corruption suspected)');
      }
      final startPos = (result['startPosition'] as num?)?.toInt();
      if (startPos == null) {
        throw StateError('native drain startPosition missing');
      }
      if (gen != _generation) {
        throw StateError('session changed during drain '
            '(generation $gen -> $_generation)');
      }
      return TransportDrain(
        bytes: bytes,
        startPosition: startPos,
        lostFrames: (result['lostFrames'] as num?)?.toInt() ?? 0,
        generation: gen,
      );
    });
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
