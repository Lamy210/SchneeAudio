/// SchneeAudio ML contracts (contracts-first, gate infrastructure).
///
/// This library defines the public interfaces, model-manifest contract,
/// and model-store verification for on-device VAD/embedding. It contains
/// NO inference implementation, NO model files, and NO network code.
/// Native execution (ORT) is gated separately; see README.md.
///
/// Approved candidates (per WOR-34 gate approval 2026-12-12):
/// - VAD: Silero VAD v5.1 (MIT)
/// - Runtime: ONNX Runtime v1.29.0 (MIT, telemetry OFF)
/// - Embedding: pending separate ADR-003 gate approval
library;

export 'src/inference_worker.dart';
export 'src/model_manifest.dart';
export 'src/model_store.dart';
export 'src/vad_worker.dart';
