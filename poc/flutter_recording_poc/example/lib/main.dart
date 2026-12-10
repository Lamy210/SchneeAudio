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
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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
  bool _starting = false;
  int _skippedTicks = 0;
  int _channels = 1;
  Map<Object?, Object?>? _stopStats;
  int _tickCount = 0;
  DrainMode _mode = DrainMode.channel;
  int _deliveredFrames = 0;
  int _lostFrames = 0;
  int _drainCount = 0;
  final _drainLatenciesMicros = <int>[];
  int _peakRssKb = 0;
  String _rss = 'unavailable';
  String _thermal = 'unknown';
  String _thermalPeak = '-';
  String _analysis = 'not run';
  Uint8List _lastBytes = Uint8List(0);
  String _status = 'idle';

  static const _thermalOrder = [
    'nominal',
    'fair',
    'light',
    'moderate',
    'serious',
    'severe',
    'critical',
    'emergency',
    'shutdown',
  ];

  int _percentile(List<int> sorted, double q) {
    if (sorted.isEmpty) return 0;
    final idx = (q * (sorted.length - 1)).round();
    return sorted[idx];
  }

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
    if (_running || _starting) {
      // Fire-and-forget stop so native capture does not outlive the
      // widget tree; failures are logged, not swallowed silently.
      unawaited(
        _client.stop().catchError((Object e) {
          debugPrint('dispose stop failed: $e');
          return <Object?, Object?>{};
        }),
      );
    }
    super.dispose();
  }

  Future<void> _start() async {
    if (_starting || _running) return;
    _starting = true;
    _drainTimer?.cancel();
    _clockTimer?.cancel();
    try {
      final fmt = await _client.start(mode: _mode);
      _channels = (fmt['channels'] as num?)?.toInt() ?? 1;
      setState(() {
        _running = true;
        _status = 'running $fmt';
        _deliveredFrames = 0;
        _lostFrames = 0;
        _drainCount = 0;
        _drainLatenciesMicros.clear();
        _peakRssKb = 0;
        _thermalPeak = '-';
        _skippedTicks = 0;
        _tickCount = 0;
        _thermal = 'unknown';
        _rss = 'unavailable';
        _stopStats = null;
        _lastBytes = Uint8List(0);
        _analysis = 'not run';
      });
      _stopwatch
        ..reset()
        ..start();
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() {});
        _refreshRss(); // RSS sampled once per second
        if (++_tickCount % 5 == 0) {
          _refreshThermal(); // thermal sampled every 5s while running
        }
      });
      _drainTimer = Timer.periodic(
        const Duration(milliseconds: 100),
        (_) => _drain(),
      );
      // Diagnostics are fire-and-forget: start must not block on
      // thermal/RSS reads (also avoids hangs under test fake-async).
      unawaited(_refreshThermal());
      unawaited(_refreshRss());
    } on PlatformException catch (e) {
      setState(() => _status = 'start failed: ${e.code} ${e.message}');
    } catch (e) {
      setState(() => _status = 'start failed: $e');
    } finally {
      _starting = false;
      if (mounted) setState(() {});
    }
  }

  bool _draining = false;
  bool _stopping = false;

  Future<void> _drain() async {
    if (_draining) {
      _skippedTicks++; // surfaced in export: ticks dropped while busy
      return;
    }
    _draining = true;
    final sw = Stopwatch()..start();
    try {
      final result = await _client
          .drain(maxFrames: 4800)
          .timeout(const Duration(seconds: 5));
      sw.stop();
      if (!mounted) return;
      setState(() {
        // Display accounting uses the negotiated framing retained
        // by the client (loss authority remains lostFrames).
        _deliveredFrames += result.bytes.length ~/ _client.bytesPerFrame;
        _lostFrames += result.lostFramesSinceLastRead;
        _lastBytes = result.bytes;
        _drainCount++;
        _drainLatenciesMicros.add(sw.elapsedMicroseconds);
        if (_drainLatenciesMicros.length > 400) {
          _drainLatenciesMicros.removeAt(0);
        }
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
    if (_stopping) return;
    _stopping = true;
    _drainTimer?.cancel();
    _clockTimer?.cancel();
    // Wait for any in-flight drain to settle before stopping so
    // tail loss accounting is not raced by a late completion.
    while (_draining) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    _stopwatch.stop();
    try {
      final stats = await _client.stop();
      _stopStats = stats;
      setState(() {
        _running = false;
        _status = 'stopped $stats elapsed=${_stopwatch.elapsed}';
      });
    } on PlatformException catch (e) {
      setState(() => _status = 'stop failed: ${e.code}');
    } catch (e) {
      setState(() => _status = 'stop failed: $e');
      _log.insert(0, 'stop-error: $e');
      if (_log.length > 20) _log.removeLast();
    } finally {
      _stopping = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _refreshThermal() async {
    String t;
    try {
      t = await _client.thermalStatus();
    } catch (_) {
      t = 'unavailable';
    }
    if (!mounted) return;
    setState(() {
      _thermal = t;
      final cur = _thermalOrder.indexOf(_thermalPeak);
      final nxt = _thermalOrder.indexOf(t);
      if (nxt > cur) _thermalPeak = t;
    });
  }

  void _analyzeLast() {
    if (_channels != 1) {
      setState(
        () => _analysis =
            'Analyze supports mono only (channels=$_channels); '
            'stereo stride extraction is NOT_RUN',
      );
      return;
    }
    // Pure-Dart level analysis of the last drained PCM16 block:
    // RMS/peak/ZCR + a coarse energy speech flag. This is NOT
    // Silero VAD and NOT an embedding (both NOT_RUN in-app).
    final b = _lastBytes;
    if (b.length < 640) {
      setState(() => _analysis = 'last drain too short (<320 frames)');
      return;
    }
    var sumSq = 0.0;
    var peak = 0;
    var crossings = 0;
    var prevSign = 0;
    for (var i = 0; i + 1 < b.length; i += 2) {
      final v = b[i] | (b[i + 1] << 8);
      final s16 = v > 32767 ? v - 65536 : v;
      sumSq += s16 * s16;
      peak = s16.abs() > peak ? s16.abs() : peak;
      final sign = s16 > 0 ? 1 : (s16 < 0 ? -1 : 0);
      if (sign != 0 && prevSign != 0 && sign != prevSign) crossings++;
      if (sign != 0) prevSign = sign;
    }
    final n = b.length ~/ 2;
    final rms = sqrt(sumSq / n);
    final rmsDb = rms <= 0 ? -120.0 : 20 * log(rms / 32768.0) / log(10);
    final zcr = crossings / n;
    final speechish = rmsDb > -45;
    setState(() {
      _analysis =
          'RMS ${rmsDb.toStringAsFixed(1)} dBFS peak=$peak '
          'ZCR=${zcr.toStringAsFixed(3)} energySpeech=$speechish '
          '(not VAD/embedding)';
    });
  }

  Future<void> _exportSummary() async {
    final sorted = [..._drainLatenciesMicros]..sort();
    final summary = jsonEncode({
      'mode': _mode.name,
      'elapsedSec': _stopwatch.elapsed.inMilliseconds / 1000,
      'deliveredFrames': _deliveredFrames,
      'lostFramesByDrain': _lostFrames,
      'nativeStopStats': _stopStats == null
          ? null
          : {
              'framesWritten': (_stopStats!['framesWritten'] as num?)?.toInt(),
              'framesLost': (_stopStats!['framesLost'] as num?)?.toInt(),
            },
      'drains': _drainCount,
      'skippedTicks': _skippedTicks,
      'drainP50Micros': _percentile(sorted, 0.50),
      'drainP95Micros': _percentile(sorted, 0.95),
      'drainP99Micros': _percentile(sorted, 0.99),
      'percentileNote': 'nearest-rank over last 400 drains',
      'peakRssKbSampled1Hz': _peakRssKb == 0 ? null : _peakRssKb,
      'thermalPeak': _thermalPeak,
      'analysis': _analysis,
      'note': 'device-eval PoC; inference NOT_RUN in this app',
    });
    await Clipboard.setData(ClipboardData(text: summary));
    if (mounted) setState(() => _status = 'summary copied to clipboard');
  }

  Future<void> _refreshRss() async {
    String rss = 'unavailable';
    try {
      final status = await File('/proc/self/status').readAsString();
      for (final line in status.split('\n')) {
        if (line.startsWith('VmRSS:')) {
          rss = line.trim();
          final kb = int.tryParse(
            line.replaceAll('VmRSS:', '').replaceAll('kB', '').trim(),
          );
          if (kb != null && kb > _peakRssKb && mounted) {
            setState(() => _peakRssKb = kb);
          }
        }
      }
    } catch (_) {
      // iOS / non-Linux: no /proc; RSS stays unavailable (NOT_RUN).
    }
    if (mounted) setState(() => _rss = rss);
  }

  @override
  Widget build(BuildContext context) {
    final avgDrainMs = _drainLatenciesMicros.isEmpty
        ? '-'
        : (_drainLatenciesMicros.reduce((a, b) => a + b) /
                  _drainLatenciesMicros.length /
                  1000)
              .toStringAsFixed(2);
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
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ElevatedButton(
                  onPressed: (_running || _starting) ? null : _start,
                  child: Text(_starting ? 'Starting…' : 'Start'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: (_running && !_stopping) ? _stop : null,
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
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _analyzeLast,
                  child: const Text('Analyze'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _exportSummary,
                  child: const Text('Export'),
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
            Text(
              'Drains: $_drainCount (last 400), avg drain $avgDrainMs ms, '
              'p95=${_percentile([..._drainLatenciesMicros]..sort(), 0.95) ~/ 1000}ms '
              'p99=${_percentile([..._drainLatenciesMicros]..sort(), 0.99) ~/ 1000}ms',
            ),
            Text(
              'Peak RSS: ${_peakRssKb == 0 ? 'unavailable' : '$_peakRssKb kB'}',
            ),
            Text('Thermal peak: $_thermalPeak'),
            Text('Analysis: $_analysis'),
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
