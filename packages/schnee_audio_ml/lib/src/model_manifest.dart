/// Model manifest: identity + integrity metadata for a bundled
/// on-device model file.
///
/// This package ships NO model files and performs NO downloads.
/// A manifest is data supplied by the app/build together with the
/// model asset; verification compares structure and caller-computed
/// digests (SHA-256 computation itself belongs to the platform/tool
/// layer, since Dart's standard library has no SHA-256).
library;

/// Binary format of a bundled model asset.
enum ModelFormat { onnx }

/// Structured manifest verification failure.
class ModelManifestError implements Exception {
  final String message;
  const ModelManifestError(this.message);
  @override
  String toString() => 'ModelManifestError: $message';
}

/// Identity/integrity metadata for one model asset.
///
/// Scope is identity + integrity ONLY (id/version/digest/size/license
/// claim). Audio-shape expectations (sample rate, channels, hop,
/// embedding dim) belong to the engine contracts in
/// inference_worker.dart, not to the manifest. The const constructor
/// does not validate; callers must call [validate] (verify() does).
/// String fields are stored as provided; blank-after-trim values are
/// rejected by validate().
class ModelManifest {
  /// Stable model identifier (e.g. 'titanet-small').
  final String id;

  /// Packaging version of this manifest entry (not the model card).
  final String version;

  /// Expected SHA-256 of the asset file, 64 lowercase hex chars.
  final String sha256Hex;

  /// Expected asset size in bytes (> 0).
  final int sizeBytes;

  /// License identifier of the weights (e.g. 'Apache-2.0'), as
  /// recorded at packaging time. Adoption decisions are a human /
  /// oss-auditor gate; this field only records the claim.
  final String licenseId;

  final ModelFormat format;

  /// Frontend identifier the weights expect (e.g. the mel frontend
  /// configuration). Embeddings are only comparable within one
  /// frontend id (see requireCompatibleEmbeddings).
  final String frontendId;

  /// Runtime version this asset was packaged/verified against
  /// (e.g. ONNX Runtime '1.24.1'), or null when unspecified.
  /// When present, [verifyRuntimeVersion] rejects mismatches —
  /// a digest-valid model under a different runtime is a different
  /// execution contract.
  final String? runtimeVersion;

  const ModelManifest({
    required this.id,
    required this.version,
    required this.sha256Hex,
    required this.sizeBytes,
    required this.licenseId,
    required this.frontendId,
    this.format = ModelFormat.onnx,
    this.runtimeVersion,
  });

  static final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

  /// Structural validation. Throws [ModelManifestError].
  void validate() {
    if (id.trim().isEmpty) {
      throw const ModelManifestError('id must not be empty');
    }
    if (version.trim().isEmpty) {
      throw const ModelManifestError('version must not be empty');
    }
    if (!_hex64.hasMatch(sha256Hex)) {
      throw const ModelManifestError(
          'sha256Hex must be 64 lowercase hex characters');
    }
    if (sizeBytes <= 0) {
      throw const ModelManifestError('sizeBytes must be > 0');
    }
    if (licenseId.trim().isEmpty) {
      throw const ModelManifestError('licenseId must not be empty');
    }
    if (frontendId.trim().isEmpty) {
      throw const ModelManifestError('frontendId must not be empty');
    }
    if (runtimeVersion != null && runtimeVersion!.trim().isEmpty) {
      throw const ModelManifestError(
          'runtimeVersion must not be blank when specified');
    }
  }

  /// True when [computedSha256Hex] (any case) equals this
  /// manifest's digest. Non-throwing convenience for routing.
  bool matchesDigest(String computedSha256Hex) {
    validate();
    return computedSha256Hex.toLowerCase() == sha256Hex;
  }

  /// Rejects when this manifest pins a runtime version and
  /// [actualRuntimeVersion] differs. No-op when unspecified.
  void verifyRuntimeVersion(String actualRuntimeVersion) {
    validate();
    final expected = runtimeVersion;
    if (expected != null && expected != actualRuntimeVersion) {
      throw ModelManifestError(
          'runtime version mismatch for $id: manifest=$expected '
          'actual=$actualRuntimeVersion');
    }
  }

  /// Verifies caller-computed [actualSizeBytes] and [computedSha256Hex]
  /// against this manifest. The computed digest is compared
  /// case-insensitively (normalized to lowercase); the manifest's own
  /// hex must already be lowercase (validate enforces). Throws
  /// [ModelManifestError] on mismatch; never silently accepts.
  void verify({
    required int actualSizeBytes,
    required String computedSha256Hex,
  }) {
    validate();
    if (actualSizeBytes != sizeBytes) {
      throw ModelManifestError(
          'size mismatch: manifest=$sizeBytes actual=$actualSizeBytes');
    }
    if (computedSha256Hex.toLowerCase() != sha256Hex) {
      throw ModelManifestError('sha256 mismatch for model $id');
    }
  }
}
