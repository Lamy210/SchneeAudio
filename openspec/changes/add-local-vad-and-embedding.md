# OpenSpec Change: add-local-vad-and-embedding

- ID: add-local-vad-and-embedding
- Lane: 4 (ML)
- Status: proposed — BLOCKED on OSS/model hard gates (per candidate)
- Depends on: define-audio-core-contracts (implemented), candidate OSS gate approval
- Affected packages: `packages/schnee_audio_ml` (planned; not yet created)

## Summary

Offline VAD and speaker Embedding with open-only model supply
(app-provided paths/assets, digest verification, no network, no automatic
download). **sherpa-onnx remains REJECT for formal adoption (G6 FAIL,
primary evidence 2026-12-10); no exception is granted by this change.**
Alternative candidates (ONNX Runtime, LiteRT, Silero VAD, WeSpeaker,
3D-Speaker) are under primary-evidence investigation; a candidate becomes
usable only when BOTH the OSS hard gate (ADR-003) and the model-weight
license pass with primary evidence. Detail:
`docs/design/local-ml-pipeline.md`, `docs/investigation/oss-audit-ai-ml.md`.

## Changes

### Planned Files

| File | Description |
|---|---|
| `packages/schnee_audio_ml/lib/src/model_store.dart` | App-supplied model path/digest verification; ModelNotPlacedError / ModelDigestMismatchError mapping. |
| `packages/schnee_audio_ml/lib/src/vad_worker.dart` | Isolate worker running the approved inference runtime; recording continues on ML failure. |
| `packages/schnee_audio_ml/lib/src/embedding_worker.dart` | Embedding extraction; modelId/version recorded on every SpeakerResult. |

## Acceptance Criteria Mapping

| Criterion | Evidence (when implemented) |
|---|---|
| ML-01 no network; missing model / digest mismatch / OOM explicitly skip ML and recording continues | Worker tests + no-network audit |
| ML-02 embedding records sample rate, model version, normalization; uncertain cases allowed | Fixture tests |
| Public API exposes no third-party types | API review; Core types only (VadSegment/SpeakerResult) |
| Recording priority under queue saturation (RES-01) | Backpressure tests |

## Non-Goals

- Diarization (ML-04, P1), ASR/TTS (P2), cloud fallback of any kind.
- Bundling model weights whose redistribution license is unverified.

## Verification Commands

```bash
# NOT_RUN until a candidate passes the gates and the package exists.
dart analyze
dart test
```

## Open Questions

- Candidate evaluation results: docs/investigation/ (2026-12-10 additions).
- ML-UKN-01..14 in local-ml-pipeline.md.
