import 'package:flutter/services.dart';

import 'flutter_recording_poc_platform_interface.dart';

/// Method/EventChannel implementation of the recording PoC channels.
class MethodChannelFlutterRecordingPoc extends FlutterRecordingPocPlatform {
  final MethodChannel _control = const MethodChannel('schnee_poc/control');
  final EventChannel _events = const EventChannel('schnee_poc/events');

  @override
  Future<Map<Object?, Object?>> start({
    required String mode,
    required int sampleRate,
    required int channels,
  }) async {
    final result = await _control.invokeMapMethod<Object?, Object?>('start', {
      'mode': mode,
      'sampleRate': sampleRate,
      'channels': channels,
    });
    return result ?? const {};
  }

  @override
  Future<Map<Object?, Object?>> stop() async {
    final result = await _control.invokeMapMethod<Object?, Object?>('stop');
    return result ?? const {};
  }

  @override
  Future<ChannelDrain> drainPcm(int maxBytes) async {
    final result = await _control.invokeMapMethod<Object?, Object?>(
      'drainPcm',
      {'maxBytes': maxBytes},
    );
    final bytes = result?['bytes'];
    return ChannelDrain(
      bytes: bytes is Uint8List ? bytes : const <int>[],
      lostFrames: (result?['lostFrames'] as num?)?.toInt() ?? 0,
      startPosition: (result?['startPosition'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Stream<Object?> get events => _events.receiveBroadcastStream();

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
