/// ISOLATED PoC: embedding extraction inside a worker isolate.
///
/// Demonstrates the planned ML-worker boundary:
/// - Samples cross the isolate boundary as an immutable byte copy
///   (no shared mutable buffers, no borrowed views).
/// - The governor lease object itself cannot cross isolates: the
///   main isolate checks it before send and translates revocation
///   into a plain 'cancel' message by hand (in this PoC the two are
///   kept in sync manually in --cancel-demo; a product worker would
///   own that translation). The worker checks the message between
///   segments. The fixed 64MiB lease estimate below is illustrative,
///   not tied to measured worker RSS.
/// - The worker owns its ORT sessions for its whole lifetime.
///
/// NOT a product dependency. Device/thread behavior is host-only
/// evidence; production worker design lives in schnee_audio_ml.
library;

import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pkgffi;
import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_poc_ort_silero/ort_runtime.dart';
import 'package:schnee_poc_ort_silero/titanet_frontend.dart';

typedef _WorkerArgs = ({
  SendPort reply,
  String libPath,
  String titanPath,
  Uint8List samplesBytes,
  List<(int, int)> segments,
});

List<double> _embedWith(OrtRuntime rt, List<String> inNames,
    List<String> outNames, Float32List samples, int start, int end) {
  final slice = Float32List.sublistView(samples, start, end);
  final fe = frontend(slice);
  final t = fe.mel.length ~/ 80;
  final melPtr = pkgffi.calloc<ffi.Float>(fe.mel.length);
  melPtr.asTypedList(fe.mel.length).setAll(0, fe.mel);
  final lenPtr = pkgffi.calloc<ffi.Int64>(1)..value = fe.frames;
  try {
    final inputs = <String,
        ({
      ffi.Pointer<ffi.Void> data,
      int bytes,
      List<int> shape,
      int elemType
    })>{
      'audio_signal': (
        data: melPtr.cast<ffi.Void>(),
        bytes: fe.mel.length * 4,
        shape: [1, 80, t],
        elemType: 1,
      ),
    };
    if (inNames.contains('length')) {
      inputs['length'] = (
        data: lenPtr.cast<ffi.Void>(),
        bytes: 8,
        shape: [1],
        elemType: 7,
      );
    }
    final outputs = rt.runGeneric(inputs: inputs, outputNames: outNames);
    return l2Norm(outputs['embs']!.toList());
  } finally {
    pkgffi.calloc
      ..free(melPtr)
      ..free(lenPtr);
  }
}

/// Worker entrypoint. Runs sequentially; checks the control port
/// between segments (await points let messages land).
Future<void> _worker(_WorkerArgs args) async {
  final control = ReceivePort();
  // Handshake means only "control channel registered", NOT "worker
  // ready": ORT sessions are created after this send. A cancel sent
  // immediately can therefore land before the first segment check
  // (observed: all segments null in --cancel-demo).
  args.reply.send(control.sendPort);
  var cancelled = false;
  control.listen((msg) {
    if (msg == 'cancel') cancelled = true;
  });
  final bytes = args.samplesBytes;
  final samples = Float32List.fromList([
    for (var i = 0; i < bytes.length; i += 4)
      ByteData.view(bytes.buffer, bytes.offsetInBytes)
          .getFloat32(i, Endian.little),
  ]);
  final rt = OrtRuntime.open(
    args.libPath,
    File(args.titanPath).readAsBytesSync(),
    intraOpThreads: 1,
  );
  try {
    final results = <List<double>?>[];
    for (final (start, end) in args.segments) {
      await Future<void>.delayed(Duration.zero); // let control land
      if (cancelled) {
        results.add(null);
        continue;
      }
      results.add(
          _embedWith(rt, rt.inputNames, rt.outputNames, samples, start, end));
    }
    args.reply.send(results);
  } finally {
    rt.close();
    control.close();
  }
}

Future<void> main(List<String> args) async {
  String arg(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final libPath = arg('--lib',
      '/tmp/schnee_poc/ort/onnxruntime-osx-arm64-1.24.1/lib/libonnxruntime.dylib');
  final titanPath = arg('--titanet', '/tmp/titanet_export/titanet_nohead.onnx');
  final inputPath = arg('--input', '/tmp/e2e_real4/input.f32');
  final cancelDemo = args.contains('--cancel-demo');
  final timeoutMs = int.tryParse(arg('--timeout-ms', '30000')) ?? 30000;

  final bytes = File(inputPath).readAsBytesSync();
  // Three 1.5s segments from the fixture timeline.
  final segments = <(int, int)>[
    (8000, 32000),
    (104000, 128000),
    (200000, 224000),
  ];

  final governor = ResourceGovernor(ResourceBudget.tier256());
  final lease = governor.tryAcquire(
      priority: WorkPriority.inference, estimatedBytes: 64 * 1024 * 1024)!;
  if (lease.isRevoked) {
    stdout.writeln('lease revoked before send; skipping (UNKNOWN path)');
    return;
  }

  final reply = ReceivePort();
  final errors = ReceivePort();
  Isolate? worker;
  final it = StreamIterator(reply);
  late List<List<double>?> results;
  try {
    worker = await Isolate.spawn<_WorkerArgs>(
        _worker,
        (
          reply: reply.sendPort,
          libPath: libPath,
          titanPath: titanPath,
          samplesBytes: Uint8List.fromList(bytes), // ownership copy
          segments: segments,
        ),
        onError: errors.sendPort);
    final it = StreamIterator(reply);
    final errorFuture = errors.first.then<Object?>((e) {
      throw StateError('worker isolate error: $e');
    });
    final controlPort = await Future.any<Object?>([
      it.moveNext().then((_) => it.current),
      errorFuture,
    ]) as SendPort;
    if (cancelDemo) {
      governor.cancelAllInferences();
      controlPort.send('cancel');
      stdout.writeln(
          'cancel demo: lease revoked=${lease.isRevoked}, cancel sent');
    }
    results = await Future.any<List<List<double>?>>([
      it.moveNext().then((_) => it.current as List<List<double>?>),
      errorFuture.then((_) => throw StateError('unreachable')),
    ]).timeout(
      Duration(milliseconds: timeoutMs),
      onTimeout: () =>
          throw TimeoutException('worker did not return within ${timeoutMs}ms'),
    );
    stdout.writeln('worker segments: '
        '${results.map((r) => r == null ? 'null(cancelled)' : 'emb[192]').join(', ')}');
  } finally {
    lease.release();
    worker?.kill(priority: Isolate.immediate);
    reply.close();
    errors.close();
    await it.cancel();
  }

  // Direct comparison on the main isolate for segment 1.
  if (!cancelDemo) {
    final rt = OrtRuntime.open(libPath, File(titanPath).readAsBytesSync());
    try {
      final samples = Float32List.fromList([
        for (var i = 0; i < bytes.length; i += 4)
          ByteData.view(bytes.buffer).getFloat32(i, Endian.little),
      ]);
      final (s, e) = segments[0];
      final direct =
          _embedWith(rt, rt.inputNames, rt.outputNames, samples, s, e);
      final viaWorker = results[0]!;
      var dot = 0.0;
      for (var i = 0; i < direct.length; i++) {
        dot += direct[i] * viaWorker[i];
      }
      stdout.writeln('worker vs direct cosine (segment 1): $dot');
      stdout.writeln(dot > 0.999999 && dot < 1.000001
          ? 'WORKER ISOLATE POC PASS'
          : 'WORKER ISOLATE POC FAIL');
    } finally {
      rt.close();
    }
  }
}
