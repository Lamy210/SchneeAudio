
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schnee_audio_flutter/schnee_audio_flutter.dart';

/// Fake transport implementing the contract (compositional test).
class FakeTransport implements RecordingTransport {
  bool started = false;

  @override
  Future<TransportFormat> start(
      {required int sampleRate, required int channels}) async {
    started = true;
    return TransportFormat(
        sampleRate: sampleRate, channels: channels, bytesPerFrame: 2);
  }

  @override
  Future<TransportStats> stop() async =>
      const TransportStats(framesWritten: 10, framesLost: 1);

  @override
  Future<TransportDrain> drain({required int maxFrames}) async =>
      TransportDrain(bytes: Uint8List(4), startPosition: 0, lostFrames: 0);

  @override
  Stream<TransportEvent> get events => const Stream.empty();

  @override
  Future<String> thermalStatus() async => 'nominal';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('transportEventFromMap', () {
    test('gap/memory/error/unknown mapping', () {
      expect(
        transportEventFromMap(
            {'type': 'gap', 'lostFrames': 7, 'reason': 'overflow'}),
        isA<TransportGapEvent>(),
      );
      final pressure = transportEventFromMap(
          {'type': 'memoryPressure', 'level': 'critical'});
      expect(pressure, isA<TransportMemoryPressureEvent>());
      expect((pressure as TransportMemoryPressureEvent).level,
          TransportPressure.critical);
      expect(transportEventFromMap({'type': 'mystery'}),
          isA<TransportErrorEvent>());
      expect(transportEventFromMap(null), isA<TransportErrorEvent>());
    });
  });

  group('MethodChannelRecordingTransport', () {
    const channel = MethodChannel('schnee_audio_flutter/recording');
    final calls = <String>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'start':
            return {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
            };
          case 'stop':
            return {'framesWritten': 42, 'framesLost': 3};
          case 'drainPcm':
            return {
              'bytes': Uint8List.fromList([1, 2, 3, 4]),
              'lostFrames': 2,
              'startPosition': 100,
            };
          case 'getThermalStatus':
            return 'fair';
          default:
            return null;
        }
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('start negotiates format; drain uses negotiated framing', () async {
      final transport = MethodChannelRecordingTransport();
      final fmt = await transport.start(sampleRate: 16000, channels: 1);
      expect(fmt.bytesPerFrame, 2);
      final drain = await transport.drain(maxFrames: 2);
      expect(drain.bytes, [1, 2, 3, 4]);
      expect(drain.startPosition, 100);
      expect(drain.lostFrames, 2);
      expect(await transport.thermalStatus(), 'fair');
      final stats = await transport.stop();
      expect(stats.framesWritten, 42);
      expect(calls, ['start', 'drainPcm', 'getThermalStatus', 'stop']);
    });

    test('drain before start throws StateError', () async {
      final transport = MethodChannelRecordingTransport();
      await expectLater(transport.drain(maxFrames: 1), throwsStateError);
    });

    test('invalid args rejected', () async {
      final transport = MethodChannelRecordingTransport();
      await expectLater(
          transport.start(sampleRate: 0, channels: 1), throwsArgumentError);
      await expectLater(transport.drain(maxFrames: 0), throwsArgumentError);
    });
  });

  test('fake transport satisfies contract shape', () async {
    final fake = FakeTransport();
    final fmt = await fake.start(sampleRate: 48000, channels: 2);
    expect(fmt, isA<TransportFormat>());
    expect(fake.started, isTrue);
  });
}
