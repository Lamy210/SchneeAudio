import 'dart:async';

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

  group('BoundedEventTransformer', () {
    test('pause drops oldest gap events beyond cap, keeps pressure', () async {
      final src = StreamController<Object?>();
      final bound = BoundedEventTransformer(maxBuffered: 4);
      final received = <TransportEvent>[];
      final sub = src.stream.transform(bound).listen(received.add);
      await Future<void>.delayed(Duration.zero);
      sub.pause();
      for (var i = 0; i < 10; i++) {
        src.add({'type': 'gap', 'lostFrames': i, 'reason': 't'});
      }
      src.add({'type': 'memoryPressure', 'level': 'critical'});
      await Future<void>.delayed(Duration.zero);
      sub.resume();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(received.length, 4); // cap applies queue-wide
      expect(received.whereType<TransportGapEvent>().map((e) => e.lostFrames),
          [7, 8, 9]);
      expect(bound.droppedGapCount, 7);
      expect(received.any((e) => e is TransportMemoryPressureEvent), isTrue);
      expect(bound.droppedGapCount, greaterThan(0));
      // Newest gaps are kept (drop-oldest semantics).
      final gaps =
          received.whereType<TransportGapEvent>().map((e) => e.lostFrames);
      expect(gaps, contains(9));
      await sub.cancel();
      await src.close();
    });

    test('pass-through preserves order and pressure events', () async {
      final src = StreamController<Object?>();
      final bound = BoundedEventTransformer(maxBuffered: 4);
      final received = <TransportEvent>[];
      final sub = src.stream.transform(bound).listen(received.add);
      await Future<void>.delayed(Duration.zero);
      for (var i = 0; i < 10; i++) {
        src.add({'type': 'gap', 'lostFrames': i, 'reason': 't'});
      }
      src.add({'type': 'memoryPressure', 'level': 'critical'});
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(received.length, 11);
      expect(received.last, isA<TransportMemoryPressureEvent>());
      expect(bound.droppedGapCount, 0);
      await sub.cancel();
      await src.close();
    });

    test('constructor rejects non-positive cap', () {
      expect(
          () => BoundedEventTransformer(maxBuffered: 0), throwsArgumentError);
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

    test('call timeout surfaces TimeoutException', () async {
      responder = (call) async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        return {
          'sampleRate': 16000,
          'channels': 1,
          'bytesPerFrame': 2,
          'streamId': 'mic-1',
          'formatRevision': 0,
        };
      };
      final transport = MethodChannelRecordingTransport(
          callTimeout: const Duration(milliseconds: 5));
      await expectLater(transport.start(sampleRate: 16000, channels: 1),
          throwsA(isA<TimeoutException>()));
    });

    test('failed stop clears framing; restart recovers', () async {
      var stopFails = true;
      responder = (call) {
        switch (call.method) {
          case 'start':
            return {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0,
            };
          case 'stop':
            if (stopFails) {
              throw PlatformException(code: 'STOP_FAILED');
            }
            return {'framesWritten': 5, 'framesLost': 0};
          case 'drainPcm':
            return {
              'bytes': Uint8List.fromList([1, 2]),
              'lostFrames': 0,
              'startPosition': 0,
            };
          default:
            return null;
        }
      };
      final transport = MethodChannelRecordingTransport();
      await transport.start(sampleRate: 16000, channels: 1);
      await expectLater(transport.stop(), throwsA(isA<PlatformException>()));
      // Framing was cleared by the failed stop attempt.
      await expectLater(transport.drain(maxFrames: 1), throwsStateError);
      stopFails = false;
      await transport.start(sampleRate: 16000, channels: 1);
      final drain = await transport.drain(maxFrames: 1);
      expect(drain.bytes, [1, 2]);
      expect(transport.generation, 2);
    });

    test('non-integer native numerics are rejected, not truncated', () async {
      final transport = MethodChannelRecordingTransport();
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 16000.5,
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0,
            }
          : null;
      await expectLater(transport.start(sampleRate: 16000, channels: 1),
          throwsA(isA<StateError>()));
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': '16000',
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0,
            }
          : null;
      await expectLater(transport.start(sampleRate: 16000, channels: 1),
          throwsA(isA<StateError>()));
    });

    test('timeout leaves transport reusable (chain not poisoned)', () async {
      var delayed = true;
      responder = (call) async {
        if (delayed) {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        return {
          'sampleRate': 16000,
          'channels': 1,
          'bytesPerFrame': 2,
          'streamId': 'mic-1',
          'formatRevision': 0,
        };
      };
      final transport = MethodChannelRecordingTransport(
          callTimeout: const Duration(milliseconds: 5));
      await expectLater(transport.start(sampleRate: 16000, channels: 1),
          throwsA(isA<TimeoutException>()));
      expect(transport.generation, 0);
      delayed = false;
      final fmt = await transport.start(sampleRate: 16000, channels: 1);
      expect(fmt.sampleRate, 16000);
      expect(transport.generation, 1);
    });

    test('encoding framing table and strict field rejection', () async {
      // pcm24 mono: bpf 3 accepted.
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 48000,
              'channels': 1,
              'bytesPerFrame': 3,
              'streamId': 'mic-1',
              'formatRevision': 0,
              'encoding': 'pcm24',
            }
          : null;
      final t1 = MethodChannelRecordingTransport();
      expect(
          (await t1.start(sampleRate: 48000, channels: 1)).encoding, 'pcm24');
      // float32 stereo: bpf 8 accepted.
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 48000,
              'channels': 2,
              'bytesPerFrame': 8,
              'streamId': 'mic-1',
              'formatRevision': 0,
              'encoding': 'float32',
            }
          : null;
      final t2 = MethodChannelRecordingTransport();
      expect((await t2.start(sampleRate: 48000, channels: 2)).bytesPerFrame, 8);
      // Unknown encoding rejected by factory validation.
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0,
              'encoding': 'adpcm',
            }
          : null;
      await expectLater(
          MethodChannelRecordingTransport()
              .start(sampleRate: 16000, channels: 1),
          throwsA(isA<ArgumentError>()));
      // Missing streamId rejected.
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
              'formatRevision': 0,
            }
          : null;
      await expectLater(
          MethodChannelRecordingTransport()
              .start(sampleRate: 16000, channels: 1),
          throwsA(isA<StateError>()));
      // Negative stop statistics rejected.
      responder = (call) => switch (call.method) {
            'start' => {
                'sampleRate': 16000,
                'channels': 1,
                'bytesPerFrame': 2,
                'streamId': 'mic-1',
                'formatRevision': 0,
              },
            'stop' => {'framesWritten': -1, 'framesLost': 0},
            _ => null,
          };
      final t3 = MethodChannelRecordingTransport();
      await t3.start(sampleRate: 16000, channels: 1);
      await expectLater(t3.stop(), throwsA(isA<StateError>()));
    });

    test('timed-out drain late completion is discarded; blocked until restart',
        () async {
      var drainCalls = 0;
      responder = (call) async {
        switch (call.method) {
          case 'start':
            return {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0,
            };
          case 'stop':
            return {'framesWritten': 0, 'framesLost': 0};
          case 'drainPcm':
            drainCalls++;
            if (drainCalls == 1) {
              await Future<void>.delayed(const Duration(milliseconds: 60));
              return {
                'bytes': Uint8List.fromList([9, 9]),
                'lostFrames': 0,
                'startPosition': 111,
              };
            }
            return {
              'bytes': Uint8List.fromList([1, 2]),
              'lostFrames': 0,
              'startPosition': 222,
            };
          default:
            return null;
        }
      };
      final transport = MethodChannelRecordingTransport(
          callTimeout: const Duration(milliseconds: 5));
      await transport.start(sampleRate: 16000, channels: 1);
      await expectLater(
          transport.drain(maxFrames: 4), throwsA(isA<TimeoutException>()));
      // Let the late native completion land; it must be discarded
      // (accounting unknown), and further drains are blocked until
      // stop/start re-establishes a boundary.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await expectLater(
          transport.drain(maxFrames: 4), throwsA(isA<StateError>()));
      expect(drainCalls, 1); // blocked drain never reached native
      await transport.stop();
      await transport.start(sampleRate: 16000, channels: 1);
      final recovered = await transport.drain(maxFrames: 4);
      expect(recovered.bytes, [1, 2]);
      expect(recovered.startPosition, 222);
      expect(recovered.generation, 2);
    });

    test('concurrent start with different args throws sync', () async {
      responder = (call) async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return {
          'sampleRate': 16000,
          'channels': 1,
          'bytesPerFrame': 2,
          'streamId': 'mic-1',
          'formatRevision': 0,
        };
      };
      final transport = MethodChannelRecordingTransport();
      final first = transport.start(sampleRate: 16000, channels: 1);
      expect(() => transport.start(sampleRate: 48000, channels: 2),
          throwsStateError);
      await first;
    });

    test('drain timeout blocks further drains until restart', () async {
      var slow = true;
      responder = (call) async {
        switch (call.method) {
          case 'start':
            return {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              'formatRevision': 0,
            };
          case 'stop':
            return {'framesWritten': 0, 'framesLost': 0};
          case 'drainPcm':
            if (slow) {
              await Future<void>.delayed(const Duration(milliseconds: 60));
            }
            return {
              'bytes': Uint8List.fromList([1, 2]),
              'lostFrames': 0,
              'startPosition': 0,
            };
          default:
            return null;
        }
      };
      final transport = MethodChannelRecordingTransport(
          callTimeout: const Duration(milliseconds: 5));
      await transport.start(sampleRate: 16000, channels: 1);
      await expectLater(
          transport.drain(maxFrames: 4), throwsA(isA<TimeoutException>()));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      // Late completion must not resurrect accounting: drains are
      // blocked until a fresh start re-establishes the boundary.
      await expectLater(
          transport.drain(maxFrames: 4), throwsA(isA<StateError>()));
      slow = false;
      await transport.stop();
      await transport.start(sampleRate: 16000, channels: 1);
      final drain = await transport.drain(maxFrames: 4);
      expect(drain.bytes, [1, 2]);
      expect(drain.generation, 2);
    });

    test('missing formatRevision and negative drain fields rejected', () async {
      final transport = MethodChannelRecordingTransport();
      responder = (call) => call.method == 'start'
          ? {
              'sampleRate': 16000,
              'channels': 1,
              'bytesPerFrame': 2,
              'streamId': 'mic-1',
              // formatRevision omitted
            }
          : null;
      await expectLater(transport.start(sampleRate: 16000, channels: 1),
          throwsA(isA<StateError>()));
      responder = (call) => switch (call.method) {
            'start' => {
                'sampleRate': 16000,
                'channels': 1,
                'bytesPerFrame': 2,
                'streamId': 'mic-1',
                'formatRevision': 0,
              },
            'drainPcm' => {
                'bytes': Uint8List.fromList([1, 2]),
                'lostFrames': -1,
                'startPosition': 0,
              },
            _ => null,
          };
      await transport.start(sampleRate: 16000, channels: 1);
      await expectLater(
          transport.drain(maxFrames: 4), throwsA(isA<StateError>()));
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
