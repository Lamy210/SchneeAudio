# Isolated PoC: ONNX Runtime + Silero VAD via Dart FFI (host)

**Not a product dependency.** This PoC package is completely separate
from `packages/schnee_audio_*`. Nothing here may be adopted into the
SDK without the Lane 4 gates in `docs/design/lane-gates.md` and human
approval (`docs/investigation/ort-silero-verification-2026-12-10.md`).

## Verified on this host (2026-12-10)

- ONNX Runtime **1.24.1** (official `onnxruntime-osx-arm64-1.24.1.tgz`)
  loaded via `dart:ffi`; `GetApi(24)` returned non-null (field offsets
  up to index 100 cross-checked between the C header and ffigen).
- `GetVersionString()` = `1.24.1`; env/session/tensor/run/release
  round-trip completed without errors.
- Silero model `v6.2.1` (`src/silero_vad/data/silero_vad.onnx`,
  2,327,524 bytes, SHA-256
  `1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3`
  — matches the independently published reference hash).
- Output dims `[1,1]`, state dims `[2,1,128]` verified at runtime.
- Silence (10×512 @16kHz): probabilities 0.0017…0.0089 (all < 0.1).
- Reset determinism: identical probability sequence after reset.
- White noise: finite probabilities in [0,1] printed (no threshold).

Device/Android/iOS performance: **NOT_RUN**.

## Telemetry status of the verified binary

`strings` inspection of the official 1.24.1 macOS dylib found no
1DS/OneCollector endpoint strings (1DS landed on POSIX in 1.29).
The PoC additionally ran with `ORT_DISABLE_TELEMETRY=1`. This is a
host probe result only; a product candidate still requires a
`--no_telemetry` custom build (see investigation doc §1) plus a
zero-connection measurement with CI environment variables unset.

## Reproduce

```bash
mkdir -p /tmp/schnee_poc/ort /tmp/schnee_poc/model
cd /tmp/schnee_poc/ort
curl -LO https://github.com/microsoft/onnxruntime/releases/download/v1.24.1/onnxruntime-osx-arm64-1.24.1.tgz
tar xzf onnxruntime-osx-arm64-1.24.1.tgz
curl -sL -o /tmp/schnee_poc/model/silero_vad.onnx \
  https://raw.githubusercontent.com/snakers4/silero-vad/v6.2.1/src/silero_vad/data/silero_vad.onnx
shasum -a 256 /tmp/schnee_poc/model/silero_vad.onnx
# expect: 1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3

cd poc/ort_silero_poc
ORT_DISABLE_TELEMETRY=1 dart bin/silero_poc.dart \
  --lib /tmp/schnee_poc/ort/onnxruntime-osx-arm64-1.24.1/lib/libonnxruntime.dylib \
  --model /tmp/schnee_poc/model/silero_vad.onnx
# expect: PoC RESULT: PASS
```

## Files

- `lib/ort_min_bindings.dart` — minimal handwritten bindings:
  OrtApi fields 0..100 in 1.24.1 header order, unneeded fields are
  `Pointer<Void>` pads, needed declarations copied from ffigen
  output for the pinned header and cross-checked against header
  field order. Regenerate with `dart run ffigen:ffigen --config
  ffigen.yaml` (adjust the machine-local header path) if the pinned
  version changes — offsets MUST be re-verified before use.
- `bin/silero_poc.dart` — stateful Silero wrapper (context 64 +
  chunk 512 -> input 576; state [2,1,128]; sr int64 scalar) and the
  host check sequence.

## Telemetry-disabled build (documented, NOT_RUN here)

Building ORT from source was not attempted in this environment.
For a product candidate (>=1.29 where POSIX telemetry defaults ON):

```bash
# Android arm64-v8a custom AAR with telemetry compiled out:
python tools/android_custom_build/build_custom_android_package.py \
  --onnxruntime_branch_or_tag v<fixed> \
  --build_settings <settings.json with --no_telemetry added> /path/to/workdir
grep -i telemetry CMakeCache.txt   # expect onnxruntime_USE_TELEMETRY=OFF

# Then verify on device with CI env vars unset:
# DNS/TCP attempts = 0, no 1DS cache files created.
```
