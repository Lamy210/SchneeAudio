// Device-evaluation app for the recording PoC (isolated).
//
// On a physical device this measures: drain loss accounting,
// delivered frames, long-run elapsed time, process RSS when the
// platform exposes it (Android /proc), OS thermal status, and
// memory-pressure events. Inference (ORT) is intentionally NOT in
// this app: model execution stays in the ORT PoC harness until a
// device build without telemetry exists for the app target.
// Network-block verification is procedural (airplane mode +
// logcat), documented in the info card below.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_recording_poc/flutter_recording_poc.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final _client = RecordingPocClient();
  StreamSubscription<PocEvent>? _eventSub;
  Timer? _drainTimer;
  Timer? _clockTimer;
  final _stopwatch = Stopwatch();
  bool _running = false;
  DrainMode _mode = DrainMode.channel;
  int _deliveredFrames = 0;
  int _lostFrames = 0;
  int _drainCount = 0;
  int _drainTotalMicros = 0;
  String _rss = 'unavailable';
  String _thermal = 'unknown';
  String _status = 'idle';
  final _log = <String>[];

  @override
  void initState() {
    super.initState();
    _eventSub = _client.events.listen((e) {
      if (!mounted) return;
      setState(() {
        _log.insert(
          0,
          '${e.type} lost=${e.lostFrames ?? '-'} '
          'reason=${e.reason ?? '-'} level=${e.level ?? '-'}',
        );
        if (_log.length > 20) _log.removeLast();
      });
    });
  }

  @override
  void dispose() {
    _drainTimer?.cancel();
    _clockTimer?.cancel();
    _eventSub?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final fmt = await _client.start(mode: _mode);
      setState(() {
        _running = true;
        _status = 'running $fmt';
        _deliveredFrames = 0;
        _lostFrames = 0;
        _drainCount = 0;
        _drainTotalMicros = 0;
      });
      _stopwatch
        ..reset()
        ..start();
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() {});
        _refreshRss(); // RSS trend sampled once per second
      });
      _drainTimer = Timer.periodic(
        const Duration(milliseconds: 100),
        (_) => _drain(),
      );
      await _refreshThermal();
      await _refreshRss();
    } on PlatformException catch (e) {
      setState(() => _status = 'start failed: ${e.code} ${e.message}');
    } catch (e) {
      setState(() => _status = 'start failed: $e');
    }
  }

  bool _draining = false;

  Future<void> _drain() async {
    if (_draining) return; // avoid overlapping in-flight drains
    _draining = true;
    final sw = Stopwatch()..start();
    try {
      final result = await _client.drain(maxFrames: 4800);
      sw.stop();
      if (!mounted) return;
      setState(() {
        // Display accounting uses the negotiated framing retained
        // by the client (loss authority remains lostFrames).
        _deliveredFrames += result.bytes.length ~/ _client.bytesPerFrame;
        _lostFrames += result.lostFramesSinceLastRead;
        _drainCount++;
        _drainTotalMicros += sw.elapsedMicroseconds;
      });
    } catch (e) {
      // Recorded, not swallowed: drain failures must be visible in
      // long-run accounting (session stays alive for diagnosis).
      if (mounted) {
        setState(() {
          _status = 'drain error: $e';
          _log.insert(0, 'drain-error: $e');
          if (_log.length > 20) _log.removeLast();
        });
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _stop() async {
    _drainTimer?.cancel();
    _clockTimer?.cancel();
    _stopwatch.stop();
    try {
      final stats = await _client.stop();
      setState(() {
        _running = false;
        _status = 'stopped $stats elapsed=${_stopwatch.elapsed}';
      });
    } on PlatformException catch (e) {
      setState(() => _status = 'stop failed: ${e.code}');
    }
  }

  Future<void> _refreshThermal() async {
    final t = await _client.thermalStatus();
    if (mounted) setState(() => _thermal = t);
  }

  Future<void> _refreshRss() async {
    String rss = 'unavailable';
    try {
      final status = await File('/proc/self/status').readAsString();
      for (final line in status.split('\n')) {
        if (line.startsWith('VmRSS:')) rss = line.trim();
      }
    } catch (_) {
      // iOS / non-Linux: no /proc; RSS stays unavailable (NOT_RUN).
    }
    if (mounted) setState(() => _rss = rss);
  }

  @override
  Widget build(BuildContext context) {
    final avgDrainMs = _drainCount == 0
        ? '-'
        : (_drainTotalMicros / _drainCount / 1000).toStringAsFixed(2);
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('SchneeAudio device-eval (PoC)')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SegmentedButton<DrainMode>(
              segments: const [
                ButtonSegment(value: DrainMode.channel, label: Text('Channel')),
                ButtonSegment(value: DrainMode.ffi, label: Text('FFI ring')),
              ],
              selected: {_mode},
              onSelectionChanged: _running
                  ? null
                  : (s) => setState(() => _mode = s.first),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                ElevatedButton(
                  onPressed: _running ? null : _start,
                  child: const Text('Start'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _running ? _stop : null,
                  child: const Text('Stop'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _refreshThermal,
                  child: const Text('Thermal'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _refreshRss,
                  child: const Text('RSS'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Status: $_status'),
            Text('Elapsed: ${_stopwatch.elapsed}'),
            Text(
              'Delivered frames (negotiated bpf=${_client.bytesPerFrame}): $_deliveredFrames',
            ),
            Text('Lost frames (drain authority): $_lostFrames'),
            Text('Drains: $_drainCount, avg drain $avgDrainMs ms'),
            Text('RSS: $_rss'),
            Text('Thermal: $_thermal'),
            const Divider(),
            const Text(
              'Network-block procedure (manual): enable airplane mode, '
              'start a >60s session, confirm no gaps attributable to '
              'network and no app network traffic in logcat. '
              'Inference RSS/RTF is NOT_RUN in this app (no ORT here).',
            ),
            const Divider(),
            const Text('Events (latest first):'),
            ..._log.map((l) => Text(l, style: const TextStyle(fontSize: 12))),
          ],
        ),
      ),
    );
  }
}
