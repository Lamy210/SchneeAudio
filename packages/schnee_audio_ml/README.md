# schnee_audio_ml (contracts-first, planned)

On-device ML layer contracts: VAD/embedding worker interfaces and the
model manifest. **No inference implementation, model files, or network
code ships in this package yet.** Native execution (ONNX Runtime) is
separate work gated by the ML lane / telemetry-build evidence in
`docs/investigation/`.

## Responsibilities (per CLAUDE.md package table)

| Concern | Owner |
|---|---|
| VAD / Embedding / model management | this package |
| Worker isolate & thread/budget enforcement | this package (future), honoring core `ResourceGovernor` budgets |
| PCM/time contracts, speaker integration | `schnee_audio_core` |
| Mel frontend (`LogMelConfig.nemoTitaNet`) | `schnee_audio_dsp` (PoCs import dsp directly today; a real ml implementation will depend on dsp directly — core does not re-export dsp) |

## Rules

- Public API exposes no third-party types (no ORT/ONNX types).
- Model assets are bundled by the app build with a `ModelManifest`
  (id/version/sha256/size/license). No downloads, ever.
- Inference implementations must honor `GovernorLease` revocation and
  `CancellationToken`; degraded inference returns null -> UNKNOWN.
- Dependency direction: ml -> core (dsp only when an implementation actually uses its frontend). Never the reverse.
  `schnee_audio_flutter` must not force-depend on this package.

## Adoption gates before any implementation lands

1. Model license decision by a human (oss-auditor hard gate).
2. Telemetry-disabled ORT build for the target platform (host and
   Android evidence exist; iOS/device runtime NOT_RUN).
3. Frontend parity per model (see titan-frontend-parity doc).
