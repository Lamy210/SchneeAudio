import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'flutter_recording_poc_method_channel.dart';

/// Result of a channel-mode drain (bytes + loss accounting).
class ChannelDrain {
  final List<int> bytes;
  final int lostFrames;
  final int startPosition;
  const ChannelDrain({
    required this.bytes,
    required this.lostFrames,
    required this.startPosition,
  });
}

/// Platform interface for the isolated recording PoC (not product API).
abstract class FlutterRecordingPocPlatform extends PlatformInterface {
  FlutterRecordingPocPlatform() : super(token: _token);

  static final Object _token = Object();

  static FlutterRecordingPocPlatform _instance =
      MethodChannelFlutterRecordingPoc();

  static FlutterRecordingPocPlatform get instance => _instance;

  static set instance(FlutterRecordingPocPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<Map<Object?, Object?>> start({
    required String mode,
    required int sampleRate,
    required int channels,
  }) => throw UnimplementedError('start() has not been implemented.');

  Future<Map<Object?, Object?>> stop() =>
      throw UnimplementedError('stop() has not been implemented.');

  /// Channel-mode drain. The native side returns bytes plus loss
  /// accounting and the absolute start position of this drain
  /// (loss authority = drain result, see ADR-009).
  Future<ChannelDrain> drainPcm(int maxBytes) =>
      throw UnimplementedError('drainPcm() has not been implemented.');

  Stream<Object?> get events =>
      throw UnimplementedError('events has not been implemented.');

  /// OS thermal status name ('nominal'/'fair'/.../'unavailable').
  /// Diagnostic only (device-eval app); NOT_RUN on host builds
  /// without a device returns 'unavailable' from native code.
  Future<String> thermalStatus() =>
      throw UnimplementedError('thermalStatus() has not been implemented.');
}
