/// Model store: verifies app-supplied model files against a [ModelManifest].
///
/// This module performs NO network I/O and NO automatic downloads. The host
/// application must place model files at a known path and supply both the
/// path and the expected manifest. Verification checks file existence,
/// size, and caller-computed SHA-256 digest.
///
/// Error mapping (ML-01):
/// - File missing → [ModelNotPlacedError] (skip ML, recording continues)
/// - Digest/size mismatch → [ModelDigestMismatchError] (skip ML, recording continues)
/// - OOM / read failure → [ResourceExhaustedError] or [PipelineError]
///   (skip ML, recording continues)
library;

import 'dart:io';

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'model_manifest.dart';

/// Result of a successful model verification.
///
/// Carries the validated manifest and the resolved file path for use by
/// inference workers. Immutable; safe to pass across Isolate boundaries
/// as a descriptor (the file itself is read separately).
class VerifiedModel {
  /// The manifest that was verified.
  final ModelManifest manifest;

  /// Absolute path to the verified model file.
  final String filePath;

  const VerifiedModel({
    required this.manifest,
    required this.filePath,
  });
}

/// Verifies a model file against its manifest without performing any
/// network I/O.
///
/// [filePath] is the app-supplied path to the model asset.
/// [manifest] describes the expected identity and integrity.
/// [computeSha256Hex] is a caller-provided function that returns the
/// lowercase hex SHA-256 of the file at [filePath]. Dart's standard
/// library has no SHA-256, so the platform/tool layer supplies this
/// (e.g., via `crypto` package or native FFI).
///
/// Throws structured errors on failure (never silently accepts):
/// - [ModelNotPlacedError] if the file does not exist
/// - [ModelDigestMismatchError] if size or digest differs
/// - [ResourceExhaustedError] if the file cannot be read due to OOM
/// - [PipelineError] wrapping other I/O failures
Future<VerifiedModel> verifyModelFile({
  required String filePath,
  required ModelManifest manifest,
  required Future<String> Function(String path) computeSha256Hex,
}) async {
  manifest.validate();

  final file = File(filePath);
  if (!await file.exists()) {
    throw ModelNotPlacedError(
      message: 'Model file not found at supplied path',
      modelFileName: _fileName(filePath),
    );
  }

  int actualSize;
  try {
    actualSize = await file.length();
  } on FileSystemException catch (e) {
    throw PipelineError(
      message: 'Failed to read model file size: ${e.message}',
      cause: DataIntegrityError(
        message: e.message.isEmpty ? 'unknown I/O error' : e.message,
      ),
    );
  } on OSError catch (e) {
    // OSError can indicate resource exhaustion (e.g., too many open files)
    if (e.errorCode == 23 || e.errorCode == 28) {
      throw ResourceExhaustedError(
        message: 'Cannot read model file (OS error ${e.errorCode}): '
            '${e.message}',
      );
    }
    throw PipelineError(
      message: 'OS error reading model file: ${e.message}',
      cause: DataIntegrityError(
          message: e.message.isEmpty ? 'unknown OS error' : e.message),
    );
  }

  if (actualSize != manifest.sizeBytes) {
    throw ModelDigestMismatchError(
      message: 'Model file size mismatch for ${manifest.id}: '
          'expected ${manifest.sizeBytes}, got $actualSize',
      expectedDigestPrefix: manifest.sha256Hex.substring(0, 8),
      actualDigestPrefix: 'size_mismatch',
      modelIdentifier: '${manifest.id}@${manifest.version}',
    );
  }

  String computedHash;
  try {
    computedHash = await computeSha256Hex(filePath);
  } on OutOfMemoryError {
    throw ResourceExhaustedError(
      message: 'Out of memory computing SHA-256 for model ${manifest.id}',
    );
  } catch (e) {
    throw PipelineError(
      message: 'Failed to compute SHA-256 for model ${manifest.id}: $e',
      cause: DataIntegrityError(message: e.toString()),
    );
  }

  if (!manifest.matchesDigest(computedHash)) {
    throw ModelDigestMismatchError(
      message: 'Model digest mismatch for ${manifest.id}',
      expectedDigestPrefix: manifest.sha256Hex.substring(0, 8),
      actualDigestPrefix: computedHash.length >= 8
          ? computedHash.substring(0, 8)
          : computedHash,
      modelIdentifier: '${manifest.id}@${manifest.version}',
    );
  }

  return VerifiedModel(manifest: manifest, filePath: filePath);
}

/// Extracts the file name from a path, omitting directory components.
/// Used in error messages to avoid leaking full filesystem paths
/// (privacy/NFR-08).
String _fileName(String path) {
  final sep = Platform.pathSeparator;
  final idx = path.lastIndexOf(sep);
  if (idx < 0) return path;
  return path.substring(idx + 1);
}
