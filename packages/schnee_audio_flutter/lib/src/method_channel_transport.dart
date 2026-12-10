/// MethodChannel implementation of [RecordingTransport].
///
/// Wire contract (proven by poc/flutter_recording_poc):
/// - Control channel `schnee_audio_flutter/recording`:
///   `start {sampleRate, channels} -> {sampleRate, channels,
///   bytesPerFrame, streamId, formatRevision, encoding?}`,
///   `stop -> {framesWritten, framesLost}`,
///   `drainPcm {maxBytes} -> {bytes, lostFrames, startPosition}`,
///   `getThermalStatus -> String`.
///   All listed numeric fields are REQUIRED (absence/type errors
///   throw); `encoding` defaults to 'pcm16' only when omitted —
///   compact natives should send it explicitly.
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

/// Reads a required integral field. Non-integer numbers (e.g.
/// 16000.5) are rejected rather than truncated: silently rounding
/// a native sample rate/framing would corrupt every downstream
/// position. Integral doubles (16000.0) are accepted.
int _reqInt(Map<Object?, Object?> map, String key) {
  final v = map[key];
  if (v is int) return v;
  if (v is double && v == v.roundToDouble() && v.abs() < 9.3e18) {
    return v.toInt();
  }
  throw StateError('native reply missing/invalid integer field: $key');
}

class MethodChannelRecordingTransport implements RecordingTransport {
  final MethodChannel _control;
  final EventChannel _events;

  /// Optional per-call timeout for native control/drain calls.
  /// Null (default) waits indefinitely — a hung native call then
  /// blocks the serialized chain; set this in production callers
  /// that need watchdog behavior.
  final Duration? callTimeout;

  final BoundedEventTransformer _eventBound = BoundedEventTransformer();

  /// Gap events dropped by the bounded event buffer (notification
  /// loss only; drain accounting is unaffected).
  int get droppedGapEventCount => _eventBound.droppedGapCount;

  Future<Map<Object?, Object?>?> _invoke(String method,
      [Map<String, Object?>? args]) async {
    final f = _control.invokeMapMethod<Object?, Object?>(method, args);
    final t = callTimeout;
    try {
      return await (t == null ? f : f.timeout(t));
    } on TimeoutException {
      // Timeout semantics: the native call is NOT cancelled by
      // Future.timeout — it may still complete later. For drains
      // that late result is discarded (see drain()), and
      // [_drainTimedOut] blocks further drains until stop/start
      // re-establishes a known accounting boundary.
      if (method == 'drainPcm') _drainTimedOut = true;
      rethrow;
    }
  }

  int? _bytesPerFrame;
  int _generation = 0;
  bool _drainTimedOut = false;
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
    this.callTimeout,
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
        final result = await _invoke('start', {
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
        _drainTimedOut = false;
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
        final result = await _invoke('stop');
        if (result == null) {
          throw StateError('native stop returned null');
        }
        final written = _reqInt(result, 'framesWritten');
        final lost = _reqInt(result, 'framesLost');
        if (written < 0 || lost < 0) {
          throw StateError('native stop returned negative statistics');
        }
        return TransportStats(framesWritten: written, framesLost: lost);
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
      if (_drainTimedOut) {
        throw StateError('previous drain timed out; native accounting '
            'is unknown — stop/start required before further drains');
      }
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
      final result = await _invoke(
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
      _events.receiveBroadcastStream().transform(_eventBound);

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
