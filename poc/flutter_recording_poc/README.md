# flutter_recording_poc — ISOLATED PoC (not a product dependency)

ADR-009 recording drain comparison: the same native producer
(Android `AudioRecord` read loop / iOS `AVAudioEngine` tap) feeds a
shared C ring buffer. Dart drains it either via FFI (`ffi` mode) or
via MethodChannel bytes (`channel` mode) so the two transports can
be measured against each other on device later.

## Status (2026-12-10, this host)

| Check | Result |
|---|---|
| `flutter analyze` | PASS |
| `flutter test` (channel mocks + fake ring) | PASS (3 tests) |
| iOS simulator build (`flutter build ios --simulator --no-codesign`) | PASS |
| Host C ring via Dart FFI (clang-compiled ring.c) | PASS (loss/position semantics match the Dart reference model) |
| Android APK build (debug) | PASS (Android SDK 36 + NDK 28.2 installed under /tmp/android-sdk on this host; `flutter build apk --debug` produced app-debug.apk containing libschnee_poc_ring.so for arm64-v8a/x86_64) |
| On-device recording / latency / GC measurement | NOT_RUN (no device) |

## Layout

- `lib/` — Dart client (`RecordingPocClient`, `FfiRingReader`,
  `RingReader` abstraction for host-test fakes).
- `android/src/main/cpp/` — `ring.c/h` (shared C ring) +
  `jni_bridge.c` (Kotlin -> ring enqueue). Built via
  `externalNativeBuild` (CMake), `arm64-v8a` + `x86_64`.
- `ios/flutter_recording_poc/Sources/CRing/` — the same ring C
  sources as a SwiftPM C target (and via podspec for CocoaPods).
- Kotlin/Swift plugins register control (`schnee_poc/control`) and
  event (`schnee_poc/events`) channels; the producer thread only
  copies into the ring / queue and posts events to the main thread.

## Modes

- `ffi`: producer writes the C ring; Dart reads it with
  `DynamicLibrary.open('libschnee_poc_ring.so')` (Android) or
  `DynamicLibrary.process()` (iOS, statically linked).
- `channel`: producer appends PCM chunks to a native queue; Dart
  calls `drainPcm` on the control channel (comparison baseline;
  note the ChannelBuffers capacity caveats in ADR-009 before ever
  adopting it).

## Rules for this PoC

- Nothing here is a product dependency. Do not add this package to
  `packages/` or depend on it from the SDK.
- The C ring semantics must stay identical to
  `packages/schnee_audio_core` `PcmRingBuffer` (absolute positions,
  loss reported exactly once, no silent drops).
- Real-device measurement protocol and acceptance thresholds:
  `docs/validation/poc-acceptance-criteria.md`.
