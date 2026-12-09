/// ISOLATED PoC (not a product dependency): ONNX Runtime via Dart FFI
/// running Silero VAD (ONNX) on the development host.
///
/// What this proves (host only, NOT device evidence):
/// - ORT 1.24.1 loads via dart:ffi; OrtApi version pin + version
///   string check; env/session/tensor/run/release round-trip works
///   with the minimal handwritten bindings (lib/ort_min_bindings.dart).
/// - Silero contract implemented as documented upstream: input
///   [1,576] = 64-sample context + 512-sample chunk (16 kHz), state
///   [2,1,128] carried by the caller, sr scalar int64. Reset restores
///   exact determinism. Silence yields low speech probability.
///
/// Telemetry: run with ORT_DISABLE_TELEMETRY=1 in the environment
/// (the official 1.24.1 macOS binary contains no 1DS endpoints per
/// strings inspection; >=1.29 POSIX builds DO default telemetry ON
/// and would require a --no_telemetry custom build for any product
/// use — see docs/investigation/ort-silero-verification-2026-12-10.md).
///
/// Usage:
///   ORT_DISABLE_TELEMETRY=1 dart bin/silero_poc.dart \
///     --lib /path/to/libonnxruntime.dylib --model /path/to/silero_vad.onnx
library;

import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pkgffi;
import 'package:schnee_poc_ort_silero/ort_min_bindings.dart';

const _ortApiVersion = 24; // ORT_API_VERSION for 1.24.x
const _logLevelWarning = 2;

typedef _EnvFn = OrtStatusPtr Function(
    int, ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<OrtEnv>>);

void _checkStatus(
    ffi.Pointer<OrtApi> api, ffi.Pointer<OrtStatus> status, String what) {
  if (status == ffi.nullptr) return;
  final code = api.ref.GetErrorCode
      .asFunction<int Function(ffi.Pointer<OrtStatus>)>()(status);
  final msgPtr = api.ref.GetErrorMessage
          .asFunction<ffi.Pointer<ffi.Char> Function(ffi.Pointer<OrtStatus>)>()(
      status);
  final msg = msgPtr == ffi.nullptr
      ? '<null error message>'
      : msgPtr.cast<pkgffi.Utf8>().toDartString();
  api.ref.ReleaseStatus
      .asFunction<void Function(ffi.Pointer<OrtStatus>)>()(status);
  throw StateError('ORT $what failed (code=$code): $msg');
}

class OrtRuntime {
  final ffi.Pointer<OrtApi> api;
  final ffi.Pointer<OrtEnv> env;
  final ffi.Pointer<OrtMemoryInfo> memInfo;
  final ffi.Pointer<OrtSession> session;
  final ffi.Pointer<OrtRunOptions> runOptions;

  OrtRuntime._(this.api, this.env, this.memInfo, this.session, this.runOptions);

  void _check(ffi.Pointer<OrtStatus> status, String what) =>
      _checkStatus(api, status, what);

  factory OrtRuntime.open(String libPath, List<int> modelBytes) {
    final lib = ffi.DynamicLibrary.open(libPath);
    final base = ortGetApiBase(lib);
    final api = base.ref.GetApi
        .asFunction<ffi.Pointer<OrtApi> Function(int)>()(_ortApiVersion);
    if (api == ffi.nullptr) {
      throw StateError(
          'GetApi($_ortApiVersion) returned null (runtime older than header?)');
    }
    final versionPtr = base.ref.GetVersionString
        .asFunction<ffi.Pointer<ffi.Char> Function()>()();
    final version = versionPtr.cast<pkgffi.Utf8>().toDartString();
    stdout.writeln('ORT version: $version');
    if (version != '1.24.1') {
      throw StateError('pinned ORT version is 1.24.1, runtime reports '
          '"$version" — regenerate bindings for the new header first');
    }

    OrtStatusPtr checkStatus(OrtStatusPtr s, String what) {
      _checkStatus(api, s, what);
      return s;
    }

    // CreateEnv
    final envOut = pkgffi.calloc<ffi.Pointer<OrtEnv>>();
    final logId = 'schnee_poc'.toNativeUtf8();
    ffi.Pointer<OrtEnv> env;
    try {
      checkStatus(
          api.ref.CreateEnv.asFunction<_EnvFn>()(
              _logLevelWarning, logId.cast<ffi.Char>(), envOut),
          'CreateEnv');
      env = envOut.value;
    } finally {
      pkgffi.calloc.free(logId);
      pkgffi.calloc.free(envOut);
    }
    final rt = OrtRuntime._(api, env, ffi.nullptr, ffi.nullptr, ffi.nullptr);

    ffi.Pointer<OrtSessionOptions> sessOpts = ffi.nullptr;
    ffi.Pointer<OrtMemoryInfo> memInfo = ffi.nullptr;
    try {
      // Best-effort telemetry disable (defense in depth; the
      // product-grade control is a --no_telemetry custom build).
      rt._check(
          api.ref.DisableTelemetryEvents
              .asFunction<OrtStatusPtr Function(ffi.Pointer<OrtEnv>)>()(env),
          'DisableTelemetryEvents');

      // MemoryInfo ("Cpu", OrtArenaAllocator=1, OrtMemTypeDefault=0)
      final memOut = pkgffi.calloc<ffi.Pointer<OrtMemoryInfo>>();
      final cpuName = 'Cpu'.toNativeUtf8();
      try {
        rt._check(
            api.ref.CreateMemoryInfo.asFunction<
                    OrtStatusPtr Function(ffi.Pointer<ffi.Char>, int, int, int,
                        ffi.Pointer<ffi.Pointer<OrtMemoryInfo>>)>()(
                cpuName.cast<ffi.Char>(), 1, 0, 0, memOut),
            'CreateMemoryInfo');
        memInfo = memOut.value;
      } finally {
        pkgffi.calloc.free(cpuName);
        pkgffi.calloc.free(memOut);
      }

      // Session options + session from array
      final optsOut = pkgffi.calloc<ffi.Pointer<OrtSessionOptions>>();
      rt._check(
          api.ref.CreateSessionOptions.asFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<ffi.Pointer<OrtSessionOptions>>)>()(optsOut),
          'CreateSessionOptions');
      sessOpts = optsOut.value;
      pkgffi.calloc.free(optsOut);

      final modelPtr = pkgffi.calloc<ffi.Uint8>(modelBytes.length);
      modelPtr.asTypedList(modelBytes.length).setAll(0, modelBytes);
      final sessOut = pkgffi.calloc<ffi.Pointer<OrtSession>>();
      ffi.Pointer<OrtSession> session = ffi.nullptr;
      try {
        rt._check(
            api.ref.CreateSessionFromArray.asFunction<
                    OrtStatusPtr Function(
                        ffi.Pointer<OrtEnv>,
                        ffi.Pointer<ffi.Void>,
                        int,
                        ffi.Pointer<OrtSessionOptions>,
                        ffi.Pointer<ffi.Pointer<OrtSession>>)>()(
                env,
                modelPtr.cast<ffi.Void>(),
                modelBytes.length,
                sessOpts,
                sessOut),
            'CreateSessionFromArray');
        session = sessOut.value;
      } finally {
        pkgffi.calloc.free(modelPtr);
        pkgffi.calloc.free(sessOut);
      }
      api.ref.ReleaseSessionOptions
              .asFunction<void Function(ffi.Pointer<OrtSessionOptions>)>()(
          sessOpts);
      sessOpts = ffi.nullptr;

      final runOut = pkgffi.calloc<ffi.Pointer<OrtRunOptions>>();
      rt._check(
          api.ref.CreateRunOptions.asFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<ffi.Pointer<OrtRunOptions>>)>()(runOut),
          'CreateRunOptions');
      final runOptions = runOut.value;
      pkgffi.calloc.free(runOut);

      return OrtRuntime._(api, env, memInfo, session, runOptions);
    } catch (e) {
      // Reverse-order cleanup of whatever was acquired.
      if (sessOpts != ffi.nullptr) {
        api.ref.ReleaseSessionOptions
                .asFunction<void Function(ffi.Pointer<OrtSessionOptions>)>()(
            sessOpts);
      }
      if (memInfo != ffi.nullptr) {
        api.ref.ReleaseMemoryInfo
            .asFunction<void Function(ffi.Pointer<OrtMemoryInfo>)>()(memInfo);
      }
      if (env != ffi.nullptr) {
        api.ref.ReleaseEnv
            .asFunction<void Function(ffi.Pointer<OrtEnv>)>()(env);
      }
      rethrow;
    }
  }

  ffi.Pointer<OrtValue> _tensor(ffi.Pointer<ffi.Void> data, int dataBytes,
      List<int> shape, int elemType) {
    final shapePtr = pkgffi.calloc<ffi.Int64>(shape.length);
    final out = pkgffi.calloc<ffi.Pointer<OrtValue>>();
    try {
      for (var i = 0; i < shape.length; i++) {
        shapePtr[i] = shape[i];
      }
      _check(
          api.ref.CreateTensorWithDataAsOrtValue.asFunction<
                  OrtStatusPtr Function(
                      ffi.Pointer<OrtMemoryInfo>,
                      ffi.Pointer<ffi.Void>,
                      int,
                      ffi.Pointer<ffi.Int64>,
                      int,
                      int,
                      ffi.Pointer<ffi.Pointer<OrtValue>>)>()(
              memInfo, data, dataBytes, shapePtr, shape.length, elemType, out),
          'CreateTensorWithDataAsOrtValue');
      return out.value;
    } finally {
      pkgffi.calloc.free(shapePtr);
      pkgffi.calloc.free(out);
    }
  }

  List<int> _dimsOf(ffi.Pointer<OrtValue> value) {
    final infoOut = pkgffi.calloc<ffi.Pointer<OrtTensorTypeAndShapeInfo>>();
    _check(
        api.ref.GetTensorTypeAndShape.asFunction<
                OrtStatusPtr Function(ffi.Pointer<OrtValue>,
                    ffi.Pointer<ffi.Pointer<OrtTensorTypeAndShapeInfo>>)>()(
            value, infoOut),
        'GetTensorTypeAndShape');
    final info = infoOut.value;
    pkgffi.calloc.free(infoOut);
    try {
      final countOut = pkgffi.calloc<ffi.Size>();
      final int count;
      try {
        _check(
            api.ref.GetDimensionsCount.asFunction<
                OrtStatusPtr Function(ffi.Pointer<OrtTensorTypeAndShapeInfo>,
                    ffi.Pointer<ffi.Size>)>()(info, countOut),
            'GetDimensionsCount');
        count = countOut.value;
      } finally {
        pkgffi.calloc.free(countOut);
      }
      final dimsPtr = pkgffi.calloc<ffi.Int64>(count);
      try {
        _check(
            api.ref.GetDimensions.asFunction<
                OrtStatusPtr Function(ffi.Pointer<OrtTensorTypeAndShapeInfo>,
                    ffi.Pointer<ffi.Int64>, int)>()(info, dimsPtr, count),
            'GetDimensions');
        return [for (var i = 0; i < count; i++) dimsPtr[i]];
      } finally {
        pkgffi.calloc.free(dimsPtr);
      }
    } finally {
      api.ref.ReleaseTensorTypeAndShapeInfo.asFunction<
          void Function(ffi.Pointer<OrtTensorTypeAndShapeInfo>)>()(info);
    }
  }

  Float32List _copyFloatData(ffi.Pointer<OrtValue> value) {
    final dataOut = pkgffi.calloc<ffi.Pointer<ffi.Void>>();
    final ffi.Pointer<ffi.Float> dataPtr;
    try {
      _check(
          api.ref.GetTensorMutableData.asFunction<
              OrtStatusPtr Function(ffi.Pointer<OrtValue>,
                  ffi.Pointer<ffi.Pointer<ffi.Void>>)>()(value, dataOut),
          'GetTensorMutableData');
      dataPtr = dataOut.value.cast<ffi.Float>();
    } finally {
      pkgffi.calloc.free(dataOut);
    }
    final dims = _dimsOf(value);
    final count = dims.fold<int>(1, (a, b) => a * b);
    return Float32List.fromList(dataPtr.asTypedList(count));
  }

  /// Runs one 512-sample chunk. Returns speech probability [0,1].
  ({double prob, List<int> outDims, List<int> stateDims}) runChunk(
    Float32List input576,
    Float32List state256,
    int sr,
    void Function(Float32List newState, Float32List newContext) onOutputs,
  ) {
    final inputPtr = pkgffi.calloc<ffi.Float>(576);
    inputPtr.asTypedList(576).setAll(0, input576);
    final statePtr = pkgffi.calloc<ffi.Float>(256);
    statePtr.asTypedList(256).setAll(0, state256);
    final srPtr = pkgffi.calloc<ffi.Int64>(1)..value = sr;
    final inputNames = pkgffi.calloc<ffi.Pointer<ffi.Char>>(3);
    final inputValues = pkgffi.calloc<ffi.Pointer<OrtValue>>(3);
    final outputNames = pkgffi.calloc<ffi.Pointer<ffi.Char>>(2);
    final outputValues = pkgffi.calloc<ffi.Pointer<OrtValue>>(2);
    final namePtrs = <ffi.Pointer<ffi.Char>>[];
    final createdInputs = <ffi.Pointer<OrtValue>>[];
    final createdOutputs = <ffi.Pointer<OrtValue>>[];
    try {
      ffi.Pointer<ffi.Char> nameZ(String s) {
        final p = s.toNativeUtf8().cast<ffi.Char>();
        namePtrs.add(p);
        return p;
      }

      inputNames[0] = nameZ('input');
      inputNames[1] = nameZ('state');
      inputNames[2] = nameZ('sr');
      outputNames[0] = nameZ('output');
      outputNames[1] = nameZ('stateN');

      inputValues[0] =
          _tensor(inputPtr.cast<ffi.Void>(), 576 * 4, [1, 576], 1 /* FLOAT */);
      createdInputs.add(inputValues[0]);
      inputValues[1] =
          _tensor(statePtr.cast<ffi.Void>(), 256 * 4, [2, 1, 128], 1);
      createdInputs.add(inputValues[1]);
      inputValues[2] = _tensor(srPtr.cast<ffi.Void>(), 8, [], 7 /* INT64 */);
      createdInputs.add(inputValues[2]);

      _check(
          api.ref.Run.asFunction<
                  OrtStatusPtr Function(
                      ffi.Pointer<OrtSession>,
                      ffi.Pointer<OrtRunOptions>,
                      ffi.Pointer<ffi.Pointer<ffi.Char>>,
                      ffi.Pointer<ffi.Pointer<OrtValue>>,
                      int,
                      ffi.Pointer<ffi.Pointer<ffi.Char>>,
                      int,
                      ffi.Pointer<ffi.Pointer<OrtValue>>)>()(
              session,
              runOptions,
              inputNames.cast<ffi.Pointer<ffi.Char>>(),
              inputValues,
              3,
              outputNames.cast<ffi.Pointer<ffi.Char>>(),
              2,
              outputValues),
          'Run');
      createdOutputs.add(outputValues[0]);
      createdOutputs.add(outputValues[1]);

      final probData = _copyFloatData(outputValues[0]);
      final outDims = _dimsOf(outputValues[0]);
      final newState = _copyFloatData(outputValues[1]);
      final stateDims = _dimsOf(outputValues[1]);
      final newContext =
          Float32List.fromList(input576.sublist(input576.length - 64));
      onOutputs(newState, newContext);
      return (prob: probData[0], outDims: outDims, stateDims: stateDims);
    } finally {
      final release = api.ref.ReleaseValue
          .asFunction<void Function(ffi.Pointer<OrtValue>)>();
      for (final v in createdOutputs) {
        release(v);
      }
      for (final v in createdInputs) {
        release(v);
      }
      for (final p in namePtrs) {
        pkgffi.calloc.free(p);
      }
      pkgffi.calloc
        ..free(inputPtr)
        ..free(statePtr)
        ..free(srPtr)
        ..free(inputNames)
        ..free(inputValues)
        ..free(outputNames)
        ..free(outputValues);
    }
  }

  bool _closed = false;

  /// Idempotent: a second close is a no-op (double-free guard).
  void close() {
    if (_closed) return;
    _closed = true;
    if (runOptions != ffi.nullptr) {
      api.ref.ReleaseRunOptions
          .asFunction<void Function(ffi.Pointer<OrtRunOptions>)>()(runOptions);
    }
    if (session != ffi.nullptr) {
      api.ref.ReleaseSession
          .asFunction<void Function(ffi.Pointer<OrtSession>)>()(session);
    }
    if (memInfo != ffi.nullptr) {
      api.ref.ReleaseMemoryInfo
          .asFunction<void Function(ffi.Pointer<OrtMemoryInfo>)>()(memInfo);
    }
    if (env != ffi.nullptr) {
      api.ref.ReleaseEnv.asFunction<void Function(ffi.Pointer<OrtEnv>)>()(env);
    }
  }
}

void main(List<String> args) {
  String arg(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final libPath = arg('--lib', '/tmp/schnee_poc/ort/libonnxruntime.dylib');
  final modelPath = arg('--model', '/tmp/schnee_poc/model/silero_vad.onnx');
  final modelBytes = File(modelPath).readAsBytesSync();
  stdout.writeln('model bytes: ${modelBytes.length}');

  final rt = OrtRuntime.open(libPath, modelBytes);
  try {
    var context = Float32List(64);
    var state = Float32List(256);

    List<double> runSilence(int chunks) {
      context = Float32List(64);
      state = Float32List(256);
      final probs = <double>[];
      for (var c = 0; c < chunks; c++) {
        final input = Float32List(576)
          ..setAll(0, context)
          ..setAll(64, Float32List(512));
        final r = rt.runChunk(input, state, 16000, (newState, newContext) {
          state = newState;
          context = newContext;
        });
        if (c == 0) {
          stdout.writeln('output dims=${r.outDims} state dims=${r.stateDims}');
        }
        probs.add(r.prob);
      }
      return probs;
    }

    final p1 = runSilence(10);
    stdout.writeln(
        'silence probs: ${p1.map((p) => p.toStringAsFixed(4)).join(', ')}');
    if (p1.any((p) => p.isNaN || p < 0 || p >= 0.1)) {
      throw StateError('silence probabilities out of expected range: $p1');
    }
    final p2 = runSilence(10);
    for (var i = 0; i < p1.length; i++) {
      if (p1[i] != p2[i]) {
        throw StateError('reset determinism failed at chunk $i');
      }
    }
    stdout.writeln('reset determinism: PASS');

    var seed = 12345;
    double noise() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff - 0.5;
    }

    context = Float32List(64);
    state = Float32List(256);
    final noiseProbs = <double>[];
    for (var c = 0; c < 5; c++) {
      final chunk =
          Float32List.fromList([for (var i = 0; i < 512; i++) noise() * 0.5]);
      final input = Float32List(576)
        ..setAll(0, context)
        ..setAll(64, chunk);
      final r = rt.runChunk(input, state, 16000, (newState, newContext) {
        state = newState;
        context = newContext;
      });
      noiseProbs.add(r.prob);
    }
    stdout.writeln(
        'noise probs: ${noiseProbs.map((p) => p.toStringAsFixed(4)).join(', ')}');
    stdout.writeln('PoC RESULT: PASS (host only; device NOT_RUN)');
  } finally {
    rt.close();
  }
}
