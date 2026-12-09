import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:test/test.dart';

AudioFormat makeFormat({
  int sampleRate = 48000,
  int channelCount = 1,
  SampleFormat sampleFormat = SampleFormat.pcmInt16,
  String streamId = 's1',
  int formatRevision = 1,
}) =>
    AudioFormat(
      sampleRate: sampleRate,
      channelCount: channelCount,
      sampleFormat: sampleFormat,
      streamId: streamId,
      formatRevision: formatRevision,
    );

void main() {
  group('bytesPerSample', () {
    test('matches SampleFormat definitions', () {
      expect(bytesPerSample(SampleFormat.pcmInt16), 2);
      expect(bytesPerSample(SampleFormat.pcmInt24), 3);
      expect(bytesPerSample(SampleFormat.pcmFloat32), 4);
    });
  });

  group('AudioFormat', () {
    test('equality includes all fields', () {
      expect(makeFormat(), makeFormat());
      expect(makeFormat().hashCode, makeFormat().hashCode);
      expect(makeFormat(formatRevision: 2), isNot(makeFormat()));
      expect(makeFormat(streamId: 's2'), isNot(makeFormat()));
      expect(makeFormat(sampleRate: 16000), isNot(makeFormat()));
    });
  });

  group('AudioFrame (C-02: constructor length validation)', () {
    test('accepts matching length for each SampleFormat', () {
      // int16 mono: 4 frames * 1 * 2 = 8 bytes
      final f16 = AudioFrame(
        format: makeFormat(),
        startPosition: 100,
        data: Uint8List(8),
        sampleCount: 4,
      );
      expect(f16.endPosition, 104);

      // int24 stereo: 4 frames * 2 * 3 = 24 bytes
      final f24 = AudioFrame(
        format:
            makeFormat(channelCount: 2, sampleFormat: SampleFormat.pcmInt24),
        startPosition: 0,
        data: Uint8List(24),
        sampleCount: 4,
      );
      expect(f24.endPosition, 4);

      // float32 mono: 4 frames * 1 * 4 = 16 bytes
      final f32 = AudioFrame(
        format: makeFormat(sampleFormat: SampleFormat.pcmFloat32),
        startPosition: 0,
        data: Float32List(4),
        sampleCount: 4,
      );
      expect(f32.endPosition, 4);
    });

    test('mismatched length throws FormatMismatchError with stream context',
        () {
      expect(
        () => AudioFrame(
          format: makeFormat(formatRevision: 7),
          startPosition: 0,
          data: Uint8List(7),
          sampleCount: 4,
        ),
        throwsA(isA<FormatMismatchError>()
            .having((e) => e.code, 'code', 'FORMAT_MISMATCH')
            .having((e) => e.streamId, 'streamId', 's1')
            .having((e) => e.formatRevision, 'formatRevision', 7)),
      );
    });

    test('negative startPosition is rejected', () {
      expect(
        () => AudioFrame(
          format: makeFormat(),
          startPosition: -1,
          data: Uint8List(0),
          sampleCount: 0,
        ),
        throwsArgumentError,
      );
    });

    test('isOwned defaults to true; borrowed view is explicit', () {
      final owned = AudioFrame(
        format: makeFormat(),
        startPosition: 0,
        data: Uint8List(2),
        sampleCount: 1,
      );
      expect(owned.isOwned, isTrue);

      final borrowed = AudioFrame(
        format: makeFormat(),
        startPosition: 0,
        data: Uint8List(2),
        sampleCount: 1,
        isOwned: false,
      );
      expect(borrowed.isOwned, isFalse);
    });
  });

  group('TimeMap (C-01/C-03, Section 3.2.1)', () {
    TimeMap makeTimeMap({
      List<TimeMapEntry>? entries,
      int resamplerDelaySamples = 0,
      int sourceSampleRate = 48000,
      int derivedSampleRate = 16000,
    }) =>
        TimeMap(
          entries: entries ??
              [
                TimeMapEntry(
                    derivedStart: 0,
                    derivedEnd: 100,
                    sourceStart: 0,
                    sourceEnd: 300),
              ],
          sourceStreamId: 's1',
          sourceFormatRevision: 3,
          sourceSampleRate: sourceSampleRate,
          derivedSampleRate: derivedSampleRate,
          resamplerDelaySamples: resamplerDelaySamples,
        );

    test('entries are a defensive copy and unmodifiable (C-03)', () {
      final source = <TimeMapEntry>[
        TimeMapEntry(
            derivedStart: 0, derivedEnd: 100, sourceStart: 0, sourceEnd: 300),
      ];
      final map = makeTimeMap(entries: source);

      source.add(TimeMapEntry(
          derivedStart: 100,
          derivedEnd: 200,
          sourceStart: 400,
          sourceEnd: 700,
          gapBefore: 100));
      expect(map.entries, hasLength(1),
          reason: 'mutating the constructor argument must not affect TimeMap');

      expect(
        () => map.entries.add(TimeMapEntry(
            derivedStart: 100,
            derivedEnd: 200,
            sourceStart: 400,
            sourceEnd: 700)),
        throwsUnsupportedError,
      );
    });

    test('negative resamplerDelaySamples throws FormatMismatchError', () {
      expect(
        () => makeTimeMap(resamplerDelaySamples: -1),
        throwsA(isA<FormatMismatchError>()
            .having((e) => e.streamId, 'streamId', 's1')
            .having((e) => e.formatRevision, 'formatRevision', 3)),
      );
    });

    test('non-positive sample rates throw FormatMismatchError', () {
      expect(() => makeTimeMap(sourceSampleRate: 0),
          throwsA(isA<FormatMismatchError>()));
      expect(() => makeTimeMap(derivedSampleRate: -16000),
          throwsA(isA<FormatMismatchError>()));
    });

    test('overlapping or unsorted derived entries are rejected', () {
      expect(
        () => makeTimeMap(entries: [
          TimeMapEntry(
              derivedStart: 0, derivedEnd: 100, sourceStart: 0, sourceEnd: 300),
          TimeMapEntry(
              derivedStart: 50,
              derivedEnd: 150,
              sourceStart: 300,
              sourceEnd: 600),
        ]),
        throwsA(isA<FormatMismatchError>()),
      );
    });

    test('adjacent entries with a deleted gap are accepted', () {
      final map = makeTimeMap(entries: [
        TimeMapEntry(
            derivedStart: 0, derivedEnd: 100, sourceStart: 0, sourceEnd: 300),
        TimeMapEntry(
            derivedStart: 100,
            derivedEnd: 200,
            sourceStart: 400,
            sourceEnd: 700,
            gapBefore: 100),
      ]);
      expect(map.entries[1].gapBefore, 100);
      expect(map.sourceSampleRate, 48000);
      expect(map.derivedSampleRate, 16000);
    });

    test('empty entries are allowed (everything removed)', () {
      expect(makeTimeMap(entries: []).entries, isEmpty);
    });
  });

  group('error hierarchy', () {
    test('ModelDigestMismatchError is a DataIntegrityError with own code', () {
      final e = ModelDigestMismatchError(
        message: 'digest mismatch',
        expectedDigestPrefix: 'abcd1234',
        actualDigestPrefix: '0000ffff',
        modelIdentifier: 'silero-vad 5.x',
      );
      expect(e, isA<DataIntegrityError>());
      expect(e, isA<SchneeAudioError>());
      expect(e.code, 'MODEL_DIGEST_MISMATCH');
      expect(e.toString(), startsWith('MODEL_DIGEST_MISMATCH:'));
    });

    test('UnsupportedFormatError is a FormatMismatchError', () {
      final e = UnsupportedFormatError(message: 'int8 not supported');
      expect(e, isA<FormatMismatchError>());
      expect(e.code, 'UNSUPPORTED_FORMAT');
    });

    test('ModelNotPlacedError exposes file name and code', () {
      final e = ModelNotPlacedError(
        message: 'model not placed',
        modelFileName: 'silero_vad.onnx',
      );
      expect(e.code, 'MODEL_NOT_PLACED');
      expect(e.modelFileName, 'silero_vad.onnx');
      expect(e.formatRevision, isNull);
    });

    test('error codes are stable machine-readable values', () {
      expect(DataIntegrityError(message: 'x').code, 'DATA_INTEGRITY');
      expect(BufferOverflowError(message: 'x').code, 'BUFFER_OVERFLOW');
      expect(CancellationError().code, 'CANCELLED');
      expect(ResourceExhaustedError(message: 'x').code, 'RESOURCE_EXHAUSTED');
      expect(
        PipelineError(message: 'x', cause: CancellationError()).code,
        'PIPELINE_ERROR',
      );
    });
  });
}
