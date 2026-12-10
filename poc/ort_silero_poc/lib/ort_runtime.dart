/// Shared minimal ONNX Runtime wrapper for the isolated PoCs.
/// (Extracted from bin/silero_poc.dart; see ../README.md.)
library;

import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pkgffi;

import 'ort_min_bindings.dart';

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

const _ortApiVersion = 24; // ORT_API_VERSION for 1.24.x
typedef _EnvFn = OrtStatusPtr Function(
    int, ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<OrtEnv>>);
const _logLevelWarning = 2;

class OrtRuntime {
  final ffi.Pointer<OrtApi> api;
  final ffi.Pointer<OrtEnv> env;
  final ffi.Pointer<OrtMemoryInfo> memInfo;
  final ffi.Pointer<OrtSession> session;
  final ffi.Pointer<OrtRunOptions> runOptions;

  OrtRuntime._(this.api, this.env, this.memInfo, this.session, this.runOptions);

  void _check(ffi.Pointer<OrtStatus> status, String what) =>
      _checkStatus(api, status, what);

  factory OrtRuntime.open(
    String libPath,
    List<int> modelBytes, {
    int? intraOpThreads,
    int? interOpThreads,
  }) {
    // Validate before any native side effects (env/session creation
    // happens below); upper-bound enforcement against governor
    // budgets is the ML caller's responsibility, not this wrapper's.
    if (intraOpThreads != null && intraOpThreads < 1) {
      throw ArgumentError.value(
          intraOpThreads, 'intraOpThreads', 'must be >= 1');
    }
    if (interOpThreads != null && interOpThreads < 1) {
      throw ArgumentError.value(
          interOpThreads, 'interOpThreads', 'must be >= 1');
    }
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
    ffi.Pointer<OrtSession> session = ffi.nullptr;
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
      try {
        rt._check(
            api.ref.CreateSessionOptions.asFunction<
                OrtStatusPtr Function(
                    ffi.Pointer<ffi.Pointer<OrtSessionOptions>>)>()(optsOut),
            'CreateSessionOptions');
        sessOpts = optsOut.value;
      } finally {
        pkgffi.calloc.free(optsOut);
      }
      // Thread control (governor budgets map to these).
      if (intraOpThreads != null) {
        rt._check(
            api.ref.SetIntraOpNumThreads.asFunction<
                OrtStatusPtr Function(ffi.Pointer<OrtSessionOptions>,
                    int)>()(sessOpts, intraOpThreads),
            'SetIntraOpNumThreads');
      }
      if (interOpThreads != null) {
        rt._check(
            api.ref.SetInterOpNumThreads.asFunction<
                OrtStatusPtr Function(ffi.Pointer<OrtSessionOptions>,
                    int)>()(sessOpts, interOpThreads),
            'SetInterOpNumThreads');
      }

      final modelPtr = pkgffi.calloc<ffi.Uint8>(modelBytes.length);
      modelPtr.asTypedList(modelBytes.length).setAll(0, modelBytes);
      final sessOut = pkgffi.calloc<ffi.Pointer<OrtSession>>();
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
      final ffi.Pointer<OrtRunOptions> runOptions;
      try {
        rt._check(
            api.ref.CreateRunOptions.asFunction<
                OrtStatusPtr Function(
                    ffi.Pointer<ffi.Pointer<OrtRunOptions>>)>()(runOut),
            'CreateRunOptions');
        runOptions = runOut.value;
      } finally {
        pkgffi.calloc.free(runOut);
      }

      return OrtRuntime._(api, env, memInfo, session, runOptions);
    } catch (e) {
      // Reverse-order cleanup of whatever was acquired.
      if (session != ffi.nullptr) {
        api.ref.ReleaseSession
            .asFunction<void Function(ffi.Pointer<OrtSession>)>()(session);
      }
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
    final ffi.Pointer<OrtTensorTypeAndShapeInfo> info;
    try {
      _check(
          api.ref.GetTensorTypeAndShape.asFunction<
                  OrtStatusPtr Function(ffi.Pointer<OrtValue>,
                      ffi.Pointer<ffi.Pointer<OrtTensorTypeAndShapeInfo>>)>()(
              value, infoOut),
          'GetTensorTypeAndShape');
      info = infoOut.value;
    } finally {
      pkgffi.calloc.free(infoOut);
    }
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

  /// Copies a FLOAT tensor's data. Non-FLOAT outputs are NOT
  /// supported by runGeneric (documented contract; PoC models here
  /// are FLOAT). INT64 etc. would be misread if passed.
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
    _checkOpen();
    if (input576.length != 576 || state256.length != 256) {
      throw ArgumentError('runChunk expects input576 (576 samples) and '
          'state256 (256 values), got ${input576.length}/${state256.length}');
    }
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

  /// Session I/O names via ORT introspection (ABI self-check:
  /// exercises OrtApi fields beyond the Silero subset).
  List<String> get inputNames => _introspectNames(isInput: true);
  List<String> get outputNames => _introspectNames(isInput: false);

  List<String> _introspectNames({required bool isInput}) {
    _checkOpen();
    ffi.Pointer<OrtAllocator> allocator() {
      final out = pkgffi.calloc<ffi.Pointer<OrtAllocator>>();
      try {
        _check(
            api.ref.GetAllocatorWithDefaultOptions.asFunction<
                OrtStatusPtr Function(
                    ffi.Pointer<ffi.Pointer<OrtAllocator>>)>()(out),
            'GetAllocatorWithDefaultOptions');
        return out.value;
      } finally {
        pkgffi.calloc.free(out);
      }
    }

    final alloc = allocator();
    final countOut = pkgffi.calloc<ffi.Size>();
    final nameOut = pkgffi.calloc<ffi.Pointer<ffi.Char>>();
    try {
      _check(
          (isInput
                  ? api.ref.SessionGetInputCount
                  : api.ref.SessionGetOutputCount)
              .asFunction<
                  OrtStatusPtr Function(ffi.Pointer<OrtSession>,
                      ffi.Pointer<ffi.Size>)>()(session, countOut),
          'SessionGetCount');
      final count = countOut.value;
      final names = <String>[];
      for (var i = 0; i < count; i++) {
        _check(
            (isInput
                        ? api.ref.SessionGetInputName
                        : api.ref.SessionGetOutputName)
                    .asFunction<
                        OrtStatusPtr Function(
                            ffi.Pointer<OrtSession>,
                            int,
                            ffi.Pointer<OrtAllocator>,
                            ffi.Pointer<ffi.Pointer<ffi.Char>>)>()(
                session, i, alloc, nameOut),
            'SessionGetName');
        final ptr = nameOut.value;
        names.add(ptr.cast<pkgffi.Utf8>().toDartString());
        _check(
            api.ref.AllocatorFree.asFunction<
                OrtStatusPtr Function(ffi.Pointer<OrtAllocator>,
                    ffi.Pointer<ffi.Void>)>()(alloc, ptr.cast<ffi.Void>()),
            'AllocatorFree');
      }
      return names;
    } finally {
      pkgffi.calloc
        ..free(countOut)
        ..free(nameOut);
    }
  }

  /// Generic float-tensor run for non-Silero models (PoC use).
  /// [inputs] maps input name -> (data pointer, byte length, shape,
  /// ONNX tensor element type). Data buffers are borrowed for the
  /// duration of the call (caller keeps them alive).
  Map<String, Float32List> runGeneric({
    required Map<
            String,
            ({
              ffi.Pointer<ffi.Void> data,
              int bytes,
              List<int> shape,
              int elemType
            })>
        inputs,
    required List<String> outputNames,
  }) {
    _checkOpen();
    final inNames = pkgffi.calloc<ffi.Pointer<ffi.Char>>(inputs.length);
    final inValues = pkgffi.calloc<ffi.Pointer<OrtValue>>(inputs.length);
    final outNames = pkgffi.calloc<ffi.Pointer<ffi.Char>>(outputNames.length);
    final outValues = pkgffi.calloc<ffi.Pointer<OrtValue>>(outputNames.length);
    final namePtrs = <ffi.Pointer<ffi.Char>>[];
    final createdInputs = <ffi.Pointer<OrtValue>>[];
    final createdOutputs = <ffi.Pointer<OrtValue>>[];
    try {
      var idx = 0;
      inputs.forEach((name, tensor) {
        final p = name.toNativeUtf8().cast<ffi.Char>();
        namePtrs.add(p);
        inNames[idx] = p;
        inValues[idx] =
            _tensor(tensor.data, tensor.bytes, tensor.shape, tensor.elemType);
        createdInputs.add(inValues[idx]);
        idx++;
      });
      for (var i = 0; i < outputNames.length; i++) {
        final p = outputNames[i].toNativeUtf8().cast<ffi.Char>();
        namePtrs.add(p);
        outNames[i] = p;
      }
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
              inNames.cast<ffi.Pointer<ffi.Char>>(),
              inValues,
              inputs.length,
              outNames.cast<ffi.Pointer<ffi.Char>>(),
              outputNames.length,
              outValues),
          'Run(generic)');
      for (var i = 0; i < outputNames.length; i++) {
        createdOutputs.add(outValues[i]);
      }
      return {
        for (var i = 0; i < outputNames.length; i++)
          outputNames[i]: _copyFloatData(outValues[i]),
      };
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
        ..free(inNames)
        ..free(inValues)
        ..free(outNames)
        ..free(outValues);
    }
  }

  bool _closed = false;

  void _checkOpen() {
    if (_closed) {
      throw StateError('OrtRuntime is closed');
    }
  }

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
