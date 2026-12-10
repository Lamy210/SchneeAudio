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

/// Reads a required numeric field; absence/type errors surface as
/// StateError naming the field (never silent zero defaults for
/// accounting-bearing values).
int _reqInt(Map<Object?, Object?> map, String key) {
  final v = map[key];
  if (v is num) return v.toInt();
  throw StateError('native reply missing/invalid numeric field: $key');
}

class MethodChannelRecordingTransport implements RecordingTransport {
  final MethodChannel _control;
  final EventChannel _events;
  int? _bytesPerFrame;
  int _generation = 0;
  Future<void> _chain = Future<void>.value();
  Future<TransportFormat>? _startInFlight;
  (int, int)? _startInFlightArgs;

  @override
  int get generation => _generation;

  /// Serializes start/stop/drain bodies (one native call at a time).
  /// No timeout is imposed here: if a native call never returns,
  /// later calls queue behind it (timeout policy is the caller's).
  /// The generation check in drain is defense-in-depth; under this
  /// serialization it cannot currently trigger from Dart-side
  /// interleavings alone.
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
    // Concurrent starts with identical args share one native start;
    // different args are a caller error, never silently merged.
    final inflight = _startInFlight;
    if (inflight != null) {
      if (_startInFlightArgs != (sampleRate, channels)) {
        throw StateError('concurrent start with different '
            'sampleRate/channels while a start is in flight');
      }
      return inflight;
    }
    _startInFlightArgs = (sampleRate, channels);
    return _startInFlight = _serialized(() async {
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
        final rate = _reqInt(result, 'sampleRate');
        final ch = _reqInt(result, 'channels');
        final bpf = _reqInt(result, 'bytesPerFrame');
        final encoding = result['encoding']?.toString() ?? 'pcm16';
        // Framing/encoding consistency is enforced by the
        // TransportFormat factory (per-encoding expected framing).
        final streamId = result['streamId']?.toString();
        if (streamId == null || streamId.trim().isEmpty) {
          throw StateError('native start missing streamId');
        }
        final format = TransportFormat(
          sampleRate: rate,
          channels: ch,
          bytesPerFrame: bpf,
          streamId: streamId,
          formatRevision: _reqInt(result, 'formatRevision'),
          encoding: encoding,
        );
        _bytesPerFrame = format.bytesPerFrame;
        _generation++;
        return format;
      } finally {
        _startInFlight = null;
        _startInFlightArgs = null;
      }
    });
  }

  @override
  Future<TransportStats> stop() async {
    return _serialized(() async {
      try {
        final result = await _control.invokeMapMethod<Object?, Object?>('stop');
        if (result == null) {
          throw StateError('native stop returned null');
        }
        return TransportStats(
          framesWritten: _reqInt(result, 'framesWritten'),
          framesLost: _reqInt(result, 'framesLost'),
        );
      } finally {
        // Stop attempt always invalidates negotiated framing on the
        // Dart side (success, null, or exception alike), so a later
        // drain can never reuse stale framing.
        _bytesPerFrame = null;
      }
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
      if (maxFrames > 0x7fffffff ~/ bpf) {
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
      final startPos = _reqInt(result, 'startPosition');
      final lost = _reqInt(result, 'lostFrames');
      if (startPos < 0 || lost < 0) {
        throw StateError('native drain returned negative '
            'startPosition/lostFrames');
      }
      if (bytes.length > maxFrames * bpf) {
        throw StateError('native drain returned ${bytes.length} bytes '
            'for maxBytes=${maxFrames * bpf}');
      }
      if (gen != _generation) {
        throw StateError('session changed during drain '
            '(generation $gen -> $_generation)');
      }
      return TransportDrain(
        bytes: bytes,
        startPosition: startPos,
        lostFrames: lost,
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
