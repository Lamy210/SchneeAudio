import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_recording_poc_example/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const control = MethodChannel('schnee_poc/control');
  var startCalls = 0;
  var stopCalls = 0;

  setUp(() {
    startCalls = 0;
    stopCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(control, (call) async {
          switch (call.method) {
            case 'start':
              startCalls++;
              return {
                'mode': 'channel',
                'sampleRate': 16000,
                'channels': 1,
                'encoding': 'pcm16',
              };
            case 'stop':
              stopCalls++;
              return {'framesWritten': 9600, 'framesLost': 3};
            case 'drainPcm':
              return {
                'bytes': Uint8List(9600),
                'lostFrames': 0,
                'startPosition': 0,
              };
            case 'getThermalStatus':
              return 'nominal';
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(control, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('eval app shows controls and stats', (tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('SchneeAudio device-eval (PoC)'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Export'), findsOneWidget);
    expect(find.textContaining('Lost frames'), findsOneWidget);
  });

  testWidgets('export copies JSON summary; dispose stops recording', (
    tester,
  ) async {
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    await tester.pumpWidget(const MyApp());
    await tester.ensureVisible(find.text('Start'));
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.ensureVisible(find.text('Stop'));
    await tester.tap(find.text('Stop'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(stopCalls, 1);
    await tester.ensureVisible(find.text('Export'));
    await tester.tap(find.text('Export'));
    await tester.pump();
    expect(clipboard, isNotNull);
    expect(clipboard, contains('nativeStopStats'));
    expect(clipboard, contains('framesWritten'));
    // Dispose while running must stop native recording.
    await tester.ensureVisible(find.text('Start'));
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final before = stopCalls;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
    expect(stopCalls, before + 1);
  });

  testWidgets('stereo session: Analyze reports mono-only guard', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(control, (call) async {
          switch (call.method) {
            case 'start':
              startCalls++;
              return {
                'mode': 'channel',
                'sampleRate': 48000,
                'channels': 2,
                'encoding': 'pcm16',
              };
            case 'stop':
              stopCalls++;
              return {'framesWritten': 0, 'framesLost': 0};
            case 'drainPcm':
              return {
                'bytes': Uint8List(9600),
                'lostFrames': 0,
                'startPosition': 0,
              };
            case 'getThermalStatus':
              return 'nominal';
            default:
              return null;
          }
        });
    await tester.pumpWidget(const MyApp());
    await tester.ensureVisible(find.text('Start'));
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.ensureVisible(find.text('Analyze'));
    await tester.tap(find.text('Analyze'));
    await tester.pump();
    expect(find.textContaining('mono only'), findsOneWidget);
    await tester.tap(find.text('Stop'));
    await tester.pump();
  });

  testWidgets('start-stop flow: double-start prevented, stats shown', (
    tester,
  ) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Let at least one 100ms drain tick fire so _lastBytes is set.
    await tester.pump(const Duration(milliseconds: 150));
    // Second tap while running (button disabled) must not re-call.
    await tester.tap(find.text('Start'), warnIfMissed: false);
    await tester.pump();
    expect(startCalls, 1);
    expect(find.textContaining('running'), findsOneWidget);
    await tester.tap(find.text('Stop'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(stopCalls, 1);
    expect(find.textContaining('stopped'), findsWidgets);
    // Analyze on zero-filled drain buffer: mono guard passes
    // (channels=1) and RMS analysis produces a value (silence).
    await tester.tap(find.text('Analyze'));
    await tester.pump();
    expect(find.textContaining('energySpeech=false'), findsOneWidget);
  });
}
