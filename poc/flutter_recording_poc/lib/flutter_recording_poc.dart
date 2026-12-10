/// ISOLATED PoC (not a product dependency): recording drain-mode
/// comparison for ADR-009 (FFI ring drain vs Platform Channel drain).
///
/// Two modes share the same native producer:
/// - [DrainMode.ffi]: Dart drains the shared C ring via dart:ffi.
/// - [DrainMode.channel]: Dart drains via MethodChannel bytes.
///
/// Host tests inject a fake [RingReader]; on-device FFI is NOT_RUN
/// until run on Android/iOS hardware (see poc README).
library;

import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pkgffi;

import 'flutter_recording_poc_platform_interface.dart';

export 'flutter_recording_poc_method_channel.dart';
export 'flutter_recording_poc_platform_interface.dart';

/// Result of one ring drain (owned bytes + loss accounting).
class RingDrain {
  final Uint8List bytes;
  final int startPosition;
  final int lostFramesSinceLastRead;
  const RingDrain({
    required this.bytes,
    required this.startPosition,
    required this.lostFramesSinceLastRead,
  });
}

/// Abstraction over the native ring so host tests can inject a fake.
abstract interface class RingReader {
  RingDrain drain({required int maxFrames, required int bytesPerFrame});
  int get availableFrames;
}

/// dart:ffi reader over the shared C ring (schnee_ring_* symbols).
class FfiRingReader implements RingReader {
  final ffi.DynamicLibrary _lib;

  late final _defaultHandle = _lib
      .lookupFunction<
        ffi.Pointer<ffi.Void> Function(),
        ffi.Pointer<ffi.Void> Function()
      >('schnee_ring_default');
  late final _readSnapshot = _lib
      .lookupFunction<
        ffi.Int32 Function(
          ffi.Pointer<ffi.Void>,
          ffi.Pointer<ffi.Void>,
          ffi.Int32,
          ffi.Pointer<ffi.LongLong>,
          ffi.Pointer<ffi.LongLong>,
        ),
        int Function(
          ffi.Pointer<ffi.Void>,
          ffi.Pointer<ffi.Void>,
          int,
          ffi.Pointer<ffi.LongLong>,
          ffi.Pointer<ffi.LongLong>,
        )
      >('schnee_ring_read_snapshot');
  late final _available = _lib
      .lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)
      >('schnee_ring_available');
  late final _bytesPerFrame = _lib
      .lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)
      >('schnee_ring_bytes_per_frame');

  ffi.Pointer<ffi.Void> get _handle => _defaultHandle();

  FfiRingReader(this._lib);

  /// Android: the JNI library is the same file the Kotlin side loaded.
  /// iOS: symbols are statically linked into the app process.
  factory FfiRingReader.loadDefault() {
    if (Platform.isAndroid) {
      return FfiRingReader(ffi.DynamicLibrary.open('libschnee_poc_ring.so'));
    }
    return FfiRingReader(ffi.DynamicLibrary.process());
  }

  /// Bytes per frame of the current default ring (0 = unknown).
  /// Callers must use this instead of assuming 2: a stereo ring has
  /// bpf=4 and draining with the wrong bpf silently drops bytes.
  int get ringBytesPerFrame => _bytesPerFrame(_handle);

  @override
  int get availableFrames => _available(_handle);

  @override
  RingDrain drain({required int maxFrames, required int bytesPerFrame}) {
    final ringBpf = ringBytesPerFrame;
    if (ringBpf > 0 && bytesPerFrame != ringBpf) {
      throw StateError(
        'bytesPerFrame mismatch: caller=$bytesPerFrame ring=$ringBpf',
      );
    }
    if (maxFrames <= 0) {
      // Zero-frame drain: snapshot reports the current position
      // without consuming pending loss.
      final startOut = pkgffi.calloc<ffi.LongLong>();
      final lostOut = pkgffi.calloc<ffi.LongLong>();
      final sink = pkgffi.calloc<ffi.Uint8>(1);
      try {
        _readSnapshot(_handle, sink.cast<ffi.Void>(), 0, startOut, lostOut);
        return RingDrain(
          bytes: Uint8List(0),
          startPosition: startOut.value,
          lostFramesSinceLastRead: 0,
        );
      } finally {
        pkgffi.calloc
          ..free(sink)
          ..free(startOut)
          ..free(lostOut);
      }
    }
    final out = pkgffi.calloc<ffi.Uint8>(maxFrames * bytesPerFrame);
    final startOut = pkgffi.calloc<ffi.LongLong>();
    final lostOut = pkgffi.calloc<ffi.LongLong>();
    try {
      // Single atomic snapshot call: start position and loss are
      // attributed to THIS drain even if the producer overflows
      // concurrently right after it.
      final frames = _readSnapshot(
        _handle,
        out.cast<ffi.Void>(),
        maxFrames,
        startOut,
        lostOut,
      );
      final bytes = Uint8List.fromList(out.asTypedList(frames * bytesPerFrame));
      return RingDrain(
        bytes: bytes,
        startPosition: startOut.value,
        lostFramesSinceLastRead: lostOut.value,
      );
    } finally {
      pkgffi.calloc
        ..free(out)
        ..free(startOut)
        ..free(lostOut);
    }
  }
}

/// Which drain transport a recording session uses.
enum DrainMode { ffi, channel }

/// Parsed native event (gap notifications etc.).
class PocEvent {
  final String type;
  final int? lostFrames;
  final String? reason;
  final String? level;
  const PocEvent({
    required this.type,
    this.lostFrames,
    this.reason,
    this.level,
  });

  factory PocEvent.fromMap(Object? raw) {
    if (raw is Map) {
      return PocEvent(
        type: raw['type']?.toString() ?? 'unknown',
        lostFrames: raw['lostFrames'] is num
            ? (raw['lostFrames'] as num).toInt()
            : null,
        reason: raw['reason']?.toString(),
        level: raw['level']?.toString(),
      );
    }
    return const PocEvent(type: 'unknown');
  }
}

/// Facade used by the PoC example/tests.
class RecordingPocClient {
  final FlutterRecordingPocPlatform _platform;
  DrainMode _mode = DrainMode.channel;
  RingReader? _ringReader;
  int _bytesPerFrame = 2;

  RecordingPocClient({FlutterRecordingPocPlatform? platform})
    : _platform = platform ?? FlutterRecordingPocPlatform.instance;

  DrainMode get mode => _mode;

  /// Negotiated bytes/frame retained from start (display accounting
  /// in the eval app; authoritative framing is native-side).
  int get bytesPerFrame => _bytesPerFrame;

  Future<Map<Object?, Object?>> start({
    required DrainMode mode,
    int sampleRate = 16000,
    int channels = 1,
    RingReader? ringReader,
  }) async {
    _mode = mode;
    _ringReader =
        ringReader ??
        (mode == DrainMode.ffi ? FfiRingReader.loadDefault() : null);
    final result = await _platform.start(
      mode: mode.name,
      sampleRate: sampleRate,
      channels: channels,
    );
    // Retain the actual format: for the FFI ring the native side may
    // downmix (Swift reports mono), so prefer the ring's own bpf
    // when available; otherwise derive PCM16 bpf from channels.
    final reader = _ringReader;
    if (reader is FfiRingReader && reader.ringBytesPerFrame > 0) {
      _bytesPerFrame = reader.ringBytesPerFrame;
    } else {
      final reported = (result['channels'] as num?)?.toInt() ?? channels;
      _bytesPerFrame = reported * 2;
    }
    return result;
  }

  Future<Map<Object?, Object?>> stop() => _platform.stop();

  /// OS thermal status (diagnostic; see platform interface).
  Future<String> thermalStatus() => _platform.thermalStatus();

  Stream<PocEvent> get events => _platform.events.map(PocEvent.fromMap);

  /// Drains up to [maxFrames] frames using the active mode.
  Future<RingDrain> drain({required int maxFrames, int? bytesPerFrame}) async {
    final bpf = bytesPerFrame ?? _bytesPerFrame;
    if (_mode == DrainMode.ffi) {
      final reader = _ringReader;
      if (reader == null) {
        throw StateError('FFI mode requires a RingReader');
      }
      return reader.drain(maxFrames: maxFrames, bytesPerFrame: bpf);
    }
    final result = await _platform.drainPcm(maxFrames * bpf);
    return RingDrain(
      bytes: Uint8List.fromList(result.bytes),
      startPosition: result.startPosition,
      lostFramesSinceLastRead: result.lostFrames,
    );
  }
}

/// Name kept for template compatibility (plugin class entry point).
class FlutterRecordingPoc {
  static Future<String?> getPlatformVersion() async {
    return 'poc';
  }
}
