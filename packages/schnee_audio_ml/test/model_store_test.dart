import 'dart:io';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_ml/schnee_audio_ml.dart';
import 'package:test/test.dart';

const _hex =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

ModelManifest _manifest({
  String id = 'silero-vad',
  String version = '5.1',
  String sha = _hex,
  int size = 2048,
  String license = 'MIT',
  String frontend = 'silero-v5',
  String? runtime,
}) =>
    ModelManifest(
      id: id,
      version: version,
      sha256Hex: sha,
      sizeBytes: size,
      licenseId: license,
      frontendId: frontend,
      runtimeVersion: runtime,
    );

/// Creates a temporary file with known content for testing.
Future<String> _createTempFile(List<int> bytes) async {
  final dir = await Directory.systemTemp.createTemp('model_store_test_');
  final file = File('${dir.path}/test_model.onnx');
  await file.writeAsBytes(bytes);
  return file.path;
}

void main() {
  group('verifyModelFile', () {
    test('success: valid model returns VerifiedModel', () async {
      final m = _manifest();
      final filePath = await _createTempFile(List.filled(2048, 0));
      try {
        final result = await verifyModelFile(
          filePath: filePath,
          manifest: m,
          computeSha256Hex: (_) async => _hex,
        );
        expect(result.manifest.id, 'silero-vad');
        expect(result.filePath, filePath);
      } finally {
        await File(filePath).delete();
      }
    });

    test('ML-01: missing file throws ModelNotPlacedError', () async {
      await expectLater(
        verifyModelFile(
          filePath: '/nonexistent/path/model.onnx',
          manifest: _manifest(),
          computeSha256Hex: (_) async => _hex,
        ),
        throwsA(isA<ModelNotPlacedError>()),
      );
    });

    test('ML-01: size mismatch throws ModelDigestMismatchError', () async {
      final m = _manifest(size: 2048);
      final filePath = await _createTempFile(List.filled(9999, 0));
      try {
        await expectLater(
          verifyModelFile(
            filePath: filePath,
            manifest: m,
            computeSha256Hex: (_) async => _hex,
          ),
          throwsA(isA<ModelDigestMismatchError>()),
        );
      } finally {
        await File(filePath).delete();
      }
    });

    test('ML-01: digest mismatch throws ModelDigestMismatchError', () async {
      final m = _manifest();
      final filePath = await _createTempFile(List.filled(2048, 0));
      try {
        await expectLater(
          verifyModelFile(
            filePath: filePath,
            manifest: m,
            computeSha256Hex: (_) async => 'f' * 64,
          ),
          throwsA(isA<ModelDigestMismatchError>()),
        );
      } finally {
        await File(filePath).delete();
      }
    });

    test('structural validation runs before file checks', () async {
      final bad = ModelManifest(
        id: '',
        version: '1',
        sha256Hex: _hex,
        sizeBytes: 1,
        licenseId: 'MIT',
        frontendId: 'f',
      );
      await expectLater(
        verifyModelFile(
          filePath: '/any/path',
          manifest: bad,
          computeSha256Hex: (_) async => _hex,
        ),
        throwsA(isA<ModelManifestError>()),
      );
    });

    test('case-insensitive digest comparison', () async {
      final m = _manifest();
      final filePath = await _createTempFile(List.filled(2048, 0));
      try {
        final result = await verifyModelFile(
          filePath: filePath,
          manifest: m,
          computeSha256Hex: (_) async => _hex.toUpperCase(),
        );
        expect(result.manifest.sha256Hex, _hex);
      } finally {
        await File(filePath).delete();
      }
    });
  });

  group('ModelNotPlacedError / ModelDigestMismatchError', () {
    test('ModelNotPlacedError carries modelFileName', () {
      final e = ModelNotPlacedError(
        message: 'not found',
        modelFileName: 'test_model.onnx',
      );
      expect(e.modelFileName, 'test_model.onnx');
      expect(e.toString(), contains('MODEL_NOT_PLACED'));
    });

    test('ModelDigestMismatchError carries digest prefixes', () {
      final e = ModelDigestMismatchError(
        message: 'mismatch',
        expectedDigestPrefix: 'abcd1234',
        actualDigestPrefix: 'efgh5678',
        modelIdentifier: 'test-model@1.0',
      );
      expect(e.expectedDigestPrefix, 'abcd1234');
      expect(e.actualDigestPrefix, 'efgh5678');
      expect(e.modelIdentifier, 'test-model@1.0');
      expect(e.toString(), contains('MODEL_DIGEST_MISMATCH'));
    });
  });
}
