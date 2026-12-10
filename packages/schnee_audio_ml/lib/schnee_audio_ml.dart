/// SchneeAudio ML contracts (planned package, contracts-first).
///
/// This library defines the public interfaces and model-manifest
/// contract for on-device VAD/embedding. It contains NO inference
/// implementation, NO model files, and NO network code. Native
/// execution (ORT) is gated separately; see README.md.
library;

export 'src/inference_worker.dart';
export 'src/model_manifest.dart';
