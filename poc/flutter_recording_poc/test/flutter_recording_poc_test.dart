import 'package:flutter/services.dart';
import 'package:flutter_recording_poc/flutter_recording_poc.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRingReader implements RingReader {
  final List<int> _bytes;
  final int _lost;
  _FakeRingReader(this._bytes, this._lost);

  @override
  int get availableFrames => _bytes.length ~/ 2;

  @override
  RingDrain drain({required int maxFrames, required int bytesPerFrame}) {
    final take = maxFrames * bytesPerFrame < _bytes.length
        ? maxFrames * bytesPerFrame
        : _bytes.length;
    return RingDrain(
      bytes: Uint8List.fromList(_bytes.sublist(0, take)),
      startPosition: 0,
      lostFramesSinceLastRead: _lost,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const control = MethodChannel('schnee_poc/control');
  const events = EventChannel('schnee_poc/events');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(control, (MethodCall call) async {
          calls.add(call);
          switch (call.method) {
            case 'start':
              return {'mode': 'channel', 'sampleRate': 16000, 'channels': 1};
            case 'stop':
              return {'framesWritten': 10, 'framesLost': 0};
            case 'drainPcm':
              return {
                'bytes': Uint8List.fromList([1, 0, 2, 0]),
                'lostFrames': 2,
                'startPosition': 5,
              };
            default:
              return null;
          }
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          events,
          MockStreamHandler.inline(
            onListen: (args, eventSink) {
              eventSink.success({
                'type': 'gap',
                'lostFrames': 7,
                'reason': 'ringBufferOverflow',
              });
            },
            onCancel: (args) {},
          ),
        );
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(control, null);
    messenger.setMockStreamHandler(events, null);
  });

  test('channel mode: start/stop/drain via MethodChannel', () async {
    final client = RecordingPocClient();
    final started = await client.start(
      mode: DrainMode.channel,
      sampleRate: 16000,
      channels: 1,
    );
    expect(started['sampleRate'], 16000);
    expect(calls.first.method, 'start');
    expect((calls.first.arguments as Map)['mode'], 'channel');

    final drained = await client.drain(maxFrames: 2, bytesPerFrame: 2);
    expect(drained.bytes, [1, 0, 2, 0]);
    expect(drained.startPosition, 5);
    expect(drained.lostFramesSinceLastRead, 2);
    expect(calls.last.method, 'drainPcm');

    final stopped = await client.stop();
    expect(stopped['framesWritten'], 10);
  });

  test('ffi mode delegates to the injected RingReader', () async {
    final client = RecordingPocClient();
    await client.start(
      mode: DrainMode.ffi,
      ringReader: _FakeRingReader([9, 0, 8, 0, 7, 0], 3),
    );
    final drained = await client.drain(maxFrames: 2, bytesPerFrame: 2);
    expect(drained.bytes, [9, 0, 8, 0]);
    expect(drained.lostFramesSinceLastRead, 3);
    await client.stop();
  });

  test('events are parsed into PocEvent', () async {
    final client = RecordingPocClient();
    final event = await client.events.first;
    expect(event.type, 'gap');
    expect(event.lostFrames, 7);
    expect(event.reason, 'ringBufferOverflow');
  });
}
