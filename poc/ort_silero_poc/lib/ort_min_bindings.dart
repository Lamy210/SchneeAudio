// GENERATED MINIMAL BINDINGS for ORT 1.24.1 (see README).
// OrtApi fields 0..100 in header order; unneeded fields are
// Pointer<Void> pads. Needed field declarations are copied
// verbatim (modulo OrtStatusPtr -> Pointer<OrtStatus>) from
// ffigen output for onnxruntime_c_api.h v1.24.1, cross-checked
// against header field order. Do not edit by hand-session.
import 'dart:ffi' as ffi;

typedef OrtStatusPtr = ffi.Pointer<OrtStatus>;

final class OrtStatus extends ffi.Opaque {}

final class OrtEnv extends ffi.Opaque {}

final class OrtSessionOptions extends ffi.Opaque {}

final class OrtSession extends ffi.Opaque {}

final class OrtRunOptions extends ffi.Opaque {}

final class OrtValue extends ffi.Opaque {}

final class OrtMemoryInfo extends ffi.Opaque {}

final class OrtTensorTypeAndShapeInfo extends ffi.Opaque {}

final class OrtAllocator extends ffi.Opaque {}

final class OrtApiBase extends ffi.Struct {
  external ffi.Pointer<
          ffi.NativeFunction<ffi.Pointer<OrtApi> Function(ffi.Uint32 version)>>
      GetApi;
  external ffi.Pointer<ffi.NativeFunction<ffi.Pointer<ffi.Char> Function()>>
      GetVersionString;
}

final class OrtApi extends ffi.Struct {
  external ffi.Pointer<ffi.Void> pad0;
  external ffi.Pointer<
          ffi.NativeFunction<
              ffi.UnsignedInt Function(ffi.Pointer<OrtStatus> status)>>
      GetErrorCode;
  external ffi.Pointer<
          ffi.NativeFunction<
              ffi.Pointer<ffi.Char> Function(ffi.Pointer<OrtStatus> status)>>
      GetErrorMessage;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(
              ffi.UnsignedInt log_severity_level,
              ffi.Pointer<ffi.Char> logid,
              ffi.Pointer<ffi.Pointer<OrtEnv>> out)>> CreateEnv;
  external ffi.Pointer<ffi.Void> pad4;
  external ffi.Pointer<ffi.Void> pad5;
  external ffi.Pointer<
          ffi.NativeFunction<OrtStatusPtr Function(ffi.Pointer<OrtEnv> env)>>
      DisableTelemetryEvents;
  external ffi.Pointer<ffi.Void> pad7;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<OrtEnv> env,
                  ffi.Pointer<ffi.Void> model_data,
                  ffi.Size model_data_length,
                  ffi.Pointer<OrtSessionOptions> options,
                  ffi.Pointer<ffi.Pointer<OrtSession>> out)>>
      CreateSessionFromArray;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(
              ffi.Pointer<OrtSession> session,
              ffi.Pointer<OrtRunOptions> run_options,
              ffi.Pointer<ffi.Pointer<ffi.Char>> input_names,
              ffi.Pointer<ffi.Pointer<OrtValue>> inputs,
              ffi.Size input_len,
              ffi.Pointer<ffi.Pointer<ffi.Char>> output_names,
              ffi.Size output_names_len,
              ffi.Pointer<ffi.Pointer<OrtValue>> outputs)>> Run;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<ffi.Pointer<OrtSessionOptions>> options)>>
      CreateSessionOptions;
  external ffi.Pointer<ffi.Void> pad11;
  external ffi.Pointer<ffi.Void> pad12;
  external ffi.Pointer<ffi.Void> pad13;
  external ffi.Pointer<ffi.Void> pad14;
  external ffi.Pointer<ffi.Void> pad15;
  external ffi.Pointer<ffi.Void> pad16;
  external ffi.Pointer<ffi.Void> pad17;
  external ffi.Pointer<ffi.Void> pad18;
  external ffi.Pointer<ffi.Void> pad19;
  external ffi.Pointer<ffi.Void> pad20;
  external ffi.Pointer<ffi.Void> pad21;
  external ffi.Pointer<ffi.Void> pad22;
  external ffi.Pointer<ffi.Void> pad23;
  // Index 24/25 in OrtApi (header order verified against
  // onnxruntime_c_api.h v1.24.1: CreateSessionOptions=10,
  // SessionGetInputCount=30 anchors match this binding).
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(ffi.Pointer<OrtSessionOptions>, ffi.Int)>>
      SetIntraOpNumThreads;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(ffi.Pointer<OrtSessionOptions>, ffi.Int)>>
      SetInterOpNumThreads;
  external ffi.Pointer<ffi.Void> pad26;
  external ffi.Pointer<ffi.Void> pad27;
  external ffi.Pointer<ffi.Void> pad28;
  external ffi.Pointer<ffi.Void> pad29;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<OrtSession> session, ffi.Pointer<ffi.Size> out)>>
      SessionGetInputCount;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<OrtSession> session, ffi.Pointer<ffi.Size> out)>>
      SessionGetOutputCount;
  external ffi.Pointer<ffi.Void> pad32;
  external ffi.Pointer<ffi.Void> pad33;
  external ffi.Pointer<ffi.Void> pad34;
  external ffi.Pointer<ffi.Void> pad35;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(
              ffi.Pointer<OrtSession> session,
              ffi.Size index,
              ffi.Pointer<OrtAllocator> allocator,
              ffi.Pointer<ffi.Pointer<ffi.Char>> value)>> SessionGetInputName;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(
              ffi.Pointer<OrtSession> session,
              ffi.Size index,
              ffi.Pointer<OrtAllocator> allocator,
              ffi.Pointer<ffi.Pointer<ffi.Char>> value)>> SessionGetOutputName;
  external ffi.Pointer<ffi.Void> pad38;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(
              ffi.Pointer<ffi.Pointer<OrtRunOptions>> out)>> CreateRunOptions;
  external ffi.Pointer<ffi.Void> pad40;
  external ffi.Pointer<ffi.Void> pad41;
  external ffi.Pointer<ffi.Void> pad42;
  external ffi.Pointer<ffi.Void> pad43;
  external ffi.Pointer<ffi.Void> pad44;
  external ffi.Pointer<ffi.Void> pad45;
  external ffi.Pointer<ffi.Void> pad46;
  external ffi.Pointer<ffi.Void> pad47;
  external ffi.Pointer<ffi.Void> pad48;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<OrtMemoryInfo> info,
                  ffi.Pointer<ffi.Void> p_data,
                  ffi.Size p_data_len,
                  ffi.Pointer<ffi.Int64> shape,
                  ffi.Size shape_len,
                  ffi.UnsignedInt type,
                  ffi.Pointer<ffi.Pointer<OrtValue>> out)>>
      CreateTensorWithDataAsOrtValue;
  external ffi.Pointer<ffi.Void> pad50;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(ffi.Pointer<OrtValue> value,
              ffi.Pointer<ffi.Pointer<ffi.Void>> out)>> GetTensorMutableData;
  external ffi.Pointer<ffi.Void> pad52;
  external ffi.Pointer<ffi.Void> pad53;
  external ffi.Pointer<ffi.Void> pad54;
  external ffi.Pointer<ffi.Void> pad55;
  external ffi.Pointer<ffi.Void> pad56;
  external ffi.Pointer<ffi.Void> pad57;
  external ffi.Pointer<ffi.Void> pad58;
  external ffi.Pointer<ffi.Void> pad59;
  external ffi.Pointer<ffi.Void> pad60;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(ffi.Pointer<OrtTensorTypeAndShapeInfo> info,
              ffi.Pointer<ffi.Size> out)>> GetDimensionsCount;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(
              ffi.Pointer<OrtTensorTypeAndShapeInfo> info,
              ffi.Pointer<ffi.Int64> dim_values,
              ffi.Size dim_values_length)>> GetDimensions;
  external ffi.Pointer<ffi.Void> pad63;
  external ffi.Pointer<ffi.Void> pad64;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(ffi.Pointer<OrtValue> value,
                  ffi.Pointer<ffi.Pointer<OrtTensorTypeAndShapeInfo>> out)>>
      GetTensorTypeAndShape;
  external ffi.Pointer<ffi.Void> pad66;
  external ffi.Pointer<ffi.Void> pad67;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(
              ffi.Pointer<ffi.Char> name,
              ffi.Int type,
              ffi.Int id,
              ffi.Int mem_type,
              ffi.Pointer<ffi.Pointer<OrtMemoryInfo>> out)>> CreateMemoryInfo;
  external ffi.Pointer<ffi.Void> pad69;
  external ffi.Pointer<ffi.Void> pad70;
  external ffi.Pointer<ffi.Void> pad71;
  external ffi.Pointer<ffi.Void> pad72;
  external ffi.Pointer<ffi.Void> pad73;
  external ffi.Pointer<ffi.Void> pad74;
  external ffi.Pointer<ffi.Void> pad75;
  external ffi.Pointer<
      ffi.NativeFunction<
          OrtStatusPtr Function(ffi.Pointer<OrtAllocator> ort_allocator,
              ffi.Pointer<ffi.Void> p)>> AllocatorFree;
  external ffi.Pointer<ffi.Void> pad77;
  external ffi.Pointer<
          ffi.NativeFunction<
              OrtStatusPtr Function(
                  ffi.Pointer<ffi.Pointer<OrtAllocator>> out)>>
      GetAllocatorWithDefaultOptions;
  external ffi.Pointer<ffi.Void> pad79;
  external ffi.Pointer<ffi.Void> pad80;
  external ffi.Pointer<ffi.Void> pad81;
  external ffi.Pointer<ffi.Void> pad82;
  external ffi.Pointer<ffi.Void> pad83;
  external ffi.Pointer<ffi.Void> pad84;
  external ffi.Pointer<ffi.Void> pad85;
  external ffi.Pointer<ffi.Void> pad86;
  external ffi.Pointer<ffi.Void> pad87;
  external ffi.Pointer<ffi.Void> pad88;
  external ffi.Pointer<ffi.Void> pad89;
  external ffi.Pointer<ffi.Void> pad90;
  external ffi.Pointer<ffi.Void> pad91;
  external ffi
      .Pointer<ffi.NativeFunction<ffi.Void Function(ffi.Pointer<OrtEnv> input)>>
      ReleaseEnv;
  external ffi.Pointer<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<OrtStatus> input)>>
      ReleaseStatus;
  external ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Pointer<OrtMemoryInfo> input)>>
      ReleaseMemoryInfo;
  external ffi.Pointer<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<OrtSession> input)>>
      ReleaseSession;
  external ffi.Pointer<
          ffi.NativeFunction<ffi.Void Function(ffi.Pointer<OrtValue> input)>>
      ReleaseValue;
  external ffi.Pointer<
          ffi
          .NativeFunction<ffi.Void Function(ffi.Pointer<OrtRunOptions> input)>>
      ReleaseRunOptions;
  external ffi.Pointer<ffi.Void> pad98;
  external ffi.Pointer<
          ffi.NativeFunction<
              ffi.Void Function(ffi.Pointer<OrtTensorTypeAndShapeInfo> input)>>
      ReleaseTensorTypeAndShapeInfo;
  external ffi.Pointer<
          ffi.NativeFunction<
              ffi.Void Function(ffi.Pointer<OrtSessionOptions> input)>>
      ReleaseSessionOptions;
}

ffi.Pointer<OrtApiBase> ortGetApiBase(ffi.DynamicLibrary lib) {
  return lib.lookupFunction<ffi.Pointer<OrtApiBase> Function(),
      ffi.Pointer<OrtApiBase> Function()>('OrtGetApiBase')();
}
