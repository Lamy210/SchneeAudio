import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schnee_audio_flutter/schnee_audio_flutter.dart';

/// Fake transport implementing the contract (compositional test).
class FakeTransport implements RecordingTransport {
  bool started = false;

  @override
  int generation = 0;

  @override
  Future<TransportFormat> start(
      {required int sampleRate, required int channels}) async {
    started = true;
    return TransportFormat(
        sampleRate: sampleRate,
        channels: channels,
        bytesPerFrame: channels * 2);
  }

  @override
  Future<TransportStats> stop() async =>
      const TransportStats(framesWritten: 10, framesLost: 1);

  @override
  Future<TransportDrain> drain({required int maxFrames}) async =>
      TransportDrain(
          bytes: Uint8List(4),
          startPosition: 0,
          lostFrames: 0,
          generation: generation);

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
      // Malformed numerics become error events, never stream-killing
      // TypeErrors and never negative loss.
      expect(transportEventFromMap({'type': 'gap', 'lostFrames': 'seven'}),
          isA<TransportErrorEvent>());
      expect(transportEventFromMap({'type': 'gap', 'lostFrames': -3}),
          isA<TransportErrorEvent>());
      expect(transportEventFromMap(null), isA<TransportErrorEvent>());
    });
  });

  group('MethodChannelRecordingTransport', () {
    const channel = MethodChannel('schnee_audio_flutter/recording');
    final calls = <String>[];
    final argsSeen = <String, Object?>{};
    Object? Function(MethodCall)? responder;

    setUp(() {
      calls.clear();
      argsSeen.clear();
      responder = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        argsSeen[call.method] = call.arguments;
        final custom = responder;
        if (custom != null) return custom(call);
        switch (call.method) {
          case 'start':
            final a = call.arguments as Map;
            final ch = (a['channels'] as num).toInt();
            return {
              'sampleRate': a['sampleRate'],
              'channels': ch,
              'bytesPerFrame': ch * 2,
              'streamId': 'mic-1',
              'formatRevision': 3,
              'encoding': 'pcm16',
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
      expect(fmt.streamId, 'mic-1');
      expect(fmt.formatRevision, 3);
      expect(fmt.toCoreAudioFormat().sampleRate, 16000);
      expect(fmt.toCoreAudioFormat().streamId, 'mic-1');
      final drain = await transport.drain(maxFrames: 2);
      expect(drain.bytes, [1, 2, 3, 4]);
      expect(drain.startPosition, 100);
      expect(drain.lostFrames, 2);
      // maxBytes must be frames * negotiated bytesPerFrame.
      expect((argsSeen['drainPcm'] as Map)['maxBytes'], 4);
      expect(await transport.thermalStatus(), 'fair');
      final stats = await transport.stop();
      expect(stats.framesWritten, 42);
      expect(calls, ['start', 'drainPcm', 'getThermalStatus', 'stop']);
    });

    test('stereo negotiation propagates (bpf=4 into maxBytes)', () async {
      final transport = MethodChannelRecordingTransport();
      final fmt = await transport.start(sampleRate: 48000, channels: 2);
      expect(fmt.bytesPerFrame, 4);
      await transport.drain(maxFrames: 10);
      expect((argsSeen['drainPcm'] as Map)['maxBytes'], 40);
    });

    test('stop clears framing; second drain throws', () async {
      final transport = MethodChannelRecordingTransport();
      await transport.start(sampleRate: 16000, channels: 1);
      await transport.stop();
      await expectLater(transport.drain(maxFrames: 1), throwsStateError);
    });

    test('native anomalies are not silently zeroed', () async {
      final transport = MethodChannelRecordingTransport();
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 0,
              'streamId': 'mic-1',
              'formatRevision': 0,
            }
          : null;
      await expectLater(transport.start(sampleRate: 16000, channels: 1),
          throwsA(anyOf(isA<StateError>(), isA<ArgumentError>())));
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0,
            }
          : null;
      await transport.start(sampleRate: 16000, channels: 1);
      await expectLater(transport.drain(maxFrames: 1), throwsStateError);
    });

    test('generation increments per start; concurrent starts share', () async {
      final transport = MethodChannelRecordingTransport();
      final f1 = transport.start(sampleRate: 16000, channels: 1);
      final f2 = transport.start(sampleRate: 16000, channels: 1);
      await Future.wait([f1, f2]);
      expect(calls.where((c) => c == 'start').length, 1);
      expect(transport.generation, 1);
      final drain = await transport.drain(maxFrames: 2);
      expect(drain.generation, 1);
      await transport.stop();
      await transport.start(sampleRate: 16000, channels: 1);
      expect(transport.generation, 2);
    });

    test('framing mismatch and missing fields are rejected', () async {
      final transport = MethodChannelRecordingTransport();
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 48000,
              'channels': 2,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0
            }
          : null;
      await expectLater(transport.start(sampleRate: 48000, channels: 2),
          throwsA(anyOf(isA<StateError>(), isA<ArgumentError>())));
      responder = (call) => call.method == 'start'
          ? {'sampleRate': 16000, 'channels': 1} // bytesPerFrame missing
          : null;
      await expectLater(
          transport.start(sampleRate: 16000, channels: 1), throwsStateError);
    });

    test('partial-frame drain payload is rejected', () async {
      final transport = MethodChannelRecordingTransport();
      await transport.start(sampleRate: 16000, channels: 1);
      responder = (call) => call.method == 'drainPcm'
          ? {
              'bytes': Uint8List.fromList([1, 2, 3]), // 3 % bpf(2) != 0
              'lostFrames': 0,
              'startPosition': 0,
            }
          : null;
      await expectLater(transport.drain(maxFrames: 2), throwsStateError);
    });

    test('drain before start throws StateError', () async {
      final transport = MethodChannelRecordingTransport();
      await expectLater(transport.drain(maxFrames: 1), throwsStateError);
    });

    test('invalid args rejected', () async {
      final transport = MethodChannelRecordingTransport();
      expect(() => transport.start(sampleRate: 0, channels: 1),
          throwsArgumentError);
      expect(() => transport.drain(maxFrames: 0), throwsArgumentError);
    });
  });

  test('fake transport satisfies contract shape', () async {
    final fake = FakeTransport();
    final fmt = await fake.start(sampleRate: 48000, channels: 2);
    expect(fmt, isA<TransportFormat>());
    expect(fake.started, isTrue);
  });
}
