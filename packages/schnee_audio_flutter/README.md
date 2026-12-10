# schnee_audio_flutter (contract-first, native pending ADR-009)

Flutter transport contract for SchneeAudio recording, plus the
MethodChannel Dart implementation. **No native code ships yet**:
the Android/iOS implementation (AudioRecord / AVAudioEngine +
shared C ring) exists only in the isolated PoC
(`poc/flutter_recording_poc`) and migrates here when ADR-009 is
approved. Until then, transport calls fail with
MissingPluginException by design.

## Why no integration facade

Apps compose `RecordingTransport` with the core `RecordingSession`
directly. Session state that a facade would duplicate already lives
in core (format epochs, hole accounting, stats, events), and the
transport boundary (bytes + absolute positions + loss events) is
exactly what must stay visible. A facade would hide it.

## Wire contract (internal consistency)

- Control channel `schnee_audio_flutter/recording`:
  `start{sampleRate,channels} -> {sampleRate,channels,bytesPerFrame}`,
  `stop -> {framesWritten,framesLost}`,
  `drainPcm{maxBytes} -> {bytes,lostFrames,startPosition}`,
  `getThermalStatus -> String`.
- Events channel `schnee_audio_flutter/recording_events` with maps
  parsed by `transportEventFromMap` (gap / memoryPressure / error).

## Dependencies

`schnee_audio_flutter -> schnee_audio_core` only. It must never
depend on `schnee_audio_ml`/`schnee_audio_dsp` (recording has no
forced ML dependency), and no package may depend on it in return
except apps.
