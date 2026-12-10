/// Flutter recording transport for SchneeAudio.
///
/// Contains the transport contract and its MethodChannel Dart half.
/// The native Android/iOS implementation is pending ADR-009 (the
/// isolated PoC in poc/flutter_recording_poc is the migration
/// source). There is deliberately no integration facade: apps
/// compose this transport with the core RecordingSession directly.
/// See README.md.
library;

export 'src/method_channel_transport.dart';
export 'src/recording_transport.dart';
