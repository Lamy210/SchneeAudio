import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

void main() {
  group('VadSegment', () {
    test('value equality', () {
      final a = VadSegment(
          startSample: 10,
          endSample: 20,
          confidence: 0.9,
          isLowConfidence: false);
      final b = VadSegment(
          startSample: 10,
          endSample: 20,
          confidence: 0.9,
          isLowConfidence: false);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
          a,
          isNot(VadSegment(
              startSample: 10,
              endSample: 20,
              confidence: 0.9,
              isLowConfidence: true)));
    });

    test('invalid ranges are rejected (release-safe factory validation)', () {
      expect(
        () => VadSegment(
            startSample: 20,
            endSample: 20,
            confidence: 0.5,
            isLowConfidence: false),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => VadSegment(
            startSample: 0,
            endSample: 10,
            confidence: 1.5,
            isLowConfidence: false),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => VadSegment(
            startSample: -1,
            endSample: 10,
            confidence: 0.5,
            isLowConfidence: false),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('ExternalSegment / AlignedSegment', () {
    test('metadata is defensively copied and unmodifiable', () {
      final metadata = <String, dynamic>{'lang': 'ja'};
      final ext = ExternalSegment(
        text: 'hello',
        derivedStart: 0,
        derivedEnd: 160,
        segmentId: 'seg-1',
        metadata: metadata,
      );
      metadata['lang'] = 'en';
      expect(ext.metadata['lang'], 'ja');
      expect(() => ext.metadata['x'] = 1, throwsUnsupportedError);
      expect(ext.segmentId, 'seg-1');
      expect(ext.text, 'hello');
    });

    test('metadata defaults to an empty map', () {
      final ext = ExternalSegment(text: 'x', derivedStart: 0, derivedEnd: 1);
      expect(ext.metadata, isEmpty);
      expect(ext.segmentId, isNull);
    });

    test('toString does not leak text (log confidentiality, NFR-08)', () {
      final ext = ExternalSegment(
          text: 'secret transcript', derivedStart: 0, derivedEnd: 10);
      expect(ext.toString(), isNot(contains('secret transcript')));

      final aligned = AlignedSegment(
        text: 'secret transcript',
        sourceStart: 0,
        sourceEnd: 30,
        gapCrossed: 1,
        isAmbiguous: true,
      );
      expect(aligned.toString(), isNot(contains('secret transcript')));
      expect(aligned.gapCrossed, 1);
      expect(aligned.isAmbiguous, isTrue);
    });

    test('invalid ranges are rejected', () {
      expect(
        () => ExternalSegment(text: 'x', derivedStart: 10, derivedEnd: 10),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => AlignedSegment(
            text: 'x',
            sourceStart: 0,
            sourceEnd: 10,
            gapCrossed: -1,
            isAmbiguous: false),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('OverlapInfo', () {
    test('valid overlap kinds construct; invalid kinds are rejected', () {
      final earlier =
          ExternalSegment(text: 'a', derivedStart: 0, derivedEnd: 100);
      final later =
          ExternalSegment(text: 'b', derivedStart: 50, derivedEnd: 150);
      final info = OverlapInfo(
        earlier: earlier,
        later: later,
        overlapStart: 50,
        overlapEnd: 100,
        type: 'partial',
      );
      expect(info.type, 'partial');

      expect(
        () => OverlapInfo(
          earlier: earlier,
          later: later,
          overlapStart: 50,
          overlapEnd: 100,
          type: 'bogus',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('SpeakerResult', () {
    test('UNKNOWN speaker is a valid, explicit result', () {
      final r = SpeakerResult(
        speakerId: SpeakerResult.unknownSpeakerId,
        startPosition: 0,
        endPosition: 100,
        confidence: null,
        modelId: 'wespeaker cnceleb 1.0',
        processingRevision: 1,
        isOverlap: false,
      );
      expect(r.isUnknown, isTrue);
      expect(r.confidence, isNull);
      expect(SpeakerResult.unknownSpeakerId, 'UNKNOWN');
    });

    test('identified speaker and equality by all fields', () {
      final a = SpeakerResult(
        speakerId: 'spk-1',
        startPosition: 0,
        endPosition: 100,
        confidence: 0.87,
        modelId: 'm 1.0',
        processingRevision: 2,
        isOverlap: true,
      );
      final b = SpeakerResult(
        speakerId: 'spk-1',
        startPosition: 0,
        endPosition: 100,
        confidence: 0.87,
        modelId: 'm 1.0',
        processingRevision: 2,
        isOverlap: true,
      );
      expect(a, b);
      expect(a.isUnknown, isFalse);
    });
  });

  group('ChunkPlan', () {
    test('value equality and validation', () {
      final a = ChunkPlan(
        sourceSpanStart: 0,
        sourceSpanEnd: 48000,
        paddingSamples: 800,
        overlapSamples: 1600,
        encodedFormat: 'pcm16',
      );
      final b = ChunkPlan(
        sourceSpanStart: 0,
        sourceSpanEnd: 48000,
        paddingSamples: 800,
        overlapSamples: 1600,
        encodedFormat: 'pcm16',
      );
      expect(a, b);
      expect(
        () => ChunkPlan(
            sourceSpanStart: 100,
            sourceSpanEnd: 100,
            paddingSamples: 0,
            overlapSamples: 0),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => ChunkPlan(
            sourceSpanStart: 0,
            sourceSpanEnd: 100,
            paddingSamples: -1,
            overlapSamples: 0),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('ProcessingMetrics', () {
    test('value equality; negative values rejected', () {
      final a = ProcessingMetrics(
        processingTime: const Duration(milliseconds: 12),
        inputBytes: 1000,
        outputBytes: 600,
        keptDuration: const Duration(seconds: 2),
        removedDuration: const Duration(seconds: 1),
        copyCount: 3,
      );
      final b = ProcessingMetrics(
        processingTime: const Duration(milliseconds: 12),
        inputBytes: 1000,
        outputBytes: 600,
        keptDuration: const Duration(seconds: 2),
        removedDuration: const Duration(seconds: 1),
        copyCount: 3,
      );
      expect(a, b);
      expect(
        () => ProcessingMetrics(
          processingTime: Duration.zero,
          inputBytes: -1,
          outputBytes: 0,
          keptDuration: Duration.zero,
          removedDuration: Duration.zero,
          copyCount: 0,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
