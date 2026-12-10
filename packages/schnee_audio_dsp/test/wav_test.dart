import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';
import 'package:schnee_audio_dsp/schnee_audio_dsp.dart';
import 'package:test/test.dart';

// Fixture basis: WAV bytes are assembled field-by-field with ByteData
// (RIFF layout per dsp-pipeline.md Section 3.1) so every corruption
// case below mutates exactly one documented field.

Uint8List buildWav({
  int channels = 1,
  int sampleRate = 16000,
  int audioFormat = 1,
  int bits = 16,
  int fmtSize = 16,
  List<int> pcm16 = const [0, 16384, -32768, 32767],
  int? declaredDataSize,
  int? declaredRiffSize,
  bool riffSig = true,
  bool waveSig = true,
  String fmtId = 'fmt ',
  String dataId = 'data',
  bool truncateData = false,
}) {
  final dataSize = declaredDataSize ?? pcm16.length * 2;
  final dataBytes = Uint8List(dataSize);
  final dv = ByteData.view(dataBytes.buffer);
  for (var i = 0; i < pcm16.length && i * 2 + 1 < dataSize; i++) {
    dv.setInt16(i * 2, pcm16[i], Endian.little);
  }
  final body =
      truncateData ? dataBytes.sublist(0, dataBytes.length - 2) : dataBytes;
  final riffSize = declaredRiffSize ?? (36 + body.length);
  final out = Uint8List(44 + body.length);
  final v = ByteData.view(out.buffer);
  void tag(int o, String s) {
    for (var i = 0; i < 4; i++) {
      v.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  tag(0, riffSig ? 'RIFF' : 'RIFX');
  v.setUint32(4, riffSize, Endian.little);
  tag(8, waveSig ? 'WAVE' : 'WAVX');
  tag(12, fmtId);
  v.setUint32(16, fmtSize, Endian.little);
  v.setUint16(20, audioFormat, Endian.little);
  v.setUint16(22, channels, Endian.little);
  v.setUint32(24, sampleRate, Endian.little);
  v.setUint32(28, sampleRate * channels * 2, Endian.little);
  v.setUint16(32, channels * 2, Endian.little);
  v.setUint16(34, bits, Endian.little);
  tag(36, dataId);
  v.setUint32(40, dataSize, Endian.little);
  out.setRange(44, 44 + body.length, body);
  return out;
}

AudioFrame pcmFrame({
  List<int> samples = const [0, 16384, -32768, 32767],
  int ch = 1,
  int rate = 16000,
  SampleFormat f = SampleFormat.pcmInt16,
}) {
  final data = Uint8List(samples.length * 2);
  final v = ByteData.view(data.buffer);
  for (var i = 0; i < samples.length; i++) {
    v.setInt16(i * 2, samples[i], Endian.little);
  }
  return AudioFrame(
    format: AudioFormat(
        sampleRate: rate,
        channelCount: ch,
        sampleFormat: f,
        streamId: 'mic',
        formatRevision: 1),
    startPosition: 0,
    data: f == SampleFormat.pcmInt16 ? data : Uint8List(samples.length * 4),
    sampleCount: samples.length ~/ ch,
  );
}

List<int> readInt16(TypedData data) {
  final v = ByteData.view(data.buffer, data.offsetInBytes, data.lengthInBytes);
  return [
    for (var i = 0; i < data.lengthInBytes ~/ 2; i++)
      v.getInt16(i * 2, Endian.little)
  ];
}

void main() {
  group('encodePcm16Wav', () {
    test('canonical 44-byte header fields', () {
      final wav = encodePcm16Wav(pcmFrame());
      expect(wav.length, 44 + 8);
      final v = ByteData.view(wav.buffer);
      String tag(int o) => String.fromCharCodes([
            v.getUint8(o),
            v.getUint8(o + 1),
            v.getUint8(o + 2),
            v.getUint8(o + 3)
          ]);
      expect(tag(0), 'RIFF');
      expect(v.getUint32(4, Endian.little), 36 + 8);
      expect(tag(8), 'WAVE');
      expect(tag(12), 'fmt ');
      expect(v.getUint32(16, Endian.little), 16);
      expect(v.getUint16(20, Endian.little), 1);
      expect(v.getUint16(22, Endian.little), 1);
      expect(v.getUint32(24, Endian.little), 16000);
      expect(v.getUint32(28, Endian.little), 32000);
      expect(v.getUint16(32, Endian.little), 2);
      expect(v.getUint16(34, Endian.little), 16);
      expect(tag(36), 'data');
      expect(v.getUint32(40, Endian.little), 8);
    });

    test('rejects non-PCM16 frames and unsupported rates', () {
      expect(() => encodePcm16Wav(pcmFrame(f: SampleFormat.pcmFloat32)),
          throwsA(isA<FormatMismatchError>()));
      expect(() => encodePcm16Wav(pcmFrame(rate: 44100)),
          throwsA(isA<FormatMismatchError>()));
    });
  });

  group('decodePcm16Wav round-trip', () {
    test('encode -> decode preserves samples and format', () {
      final frame = pcmFrame(samples: [1, -2, 300, -4000], ch: 2, rate: 48000);
      final decoded = decodePcm16Wav(encodePcm16Wav(frame),
          streamId: 'mic', formatRevision: 5);
      expect(decoded.format.channelCount, 2);
      expect(decoded.format.sampleRate, 48000);
      expect(decoded.format.formatRevision, 5);
      expect(decoded.sampleCount, 2);
      expect(readInt16(decoded.data), [1, -2, 300, -4000]);
    });

    test('decode -> encode is byte-identical for canonical input', () {
      final wav = buildWav();
      final decoded = decodePcm16Wav(wav, streamId: 'mic');
      expect(encodePcm16Wav(decoded), wav);
    });
  });

  group('decodePcm16Wav rejections (Section 3.2 table)', () {
    test('missing RIFF/WAVE signature -> FormatMismatchError', () {
      expect(() => decodePcm16Wav(buildWav(riffSig: false), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
      expect(() => decodePcm16Wav(buildWav(waveSig: false), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
    });

    test('too-small files -> DataIntegrityError', () {
      expect(() => decodePcm16Wav(Uint8List(0), streamId: 's'),
          throwsA(isA<DataIntegrityError>()));
      // Valid signatures but truncated before the 44-byte header.
      final short = buildWav().sublist(0, 20);
      expect(() => decodePcm16Wav(short, streamId: 's'),
          throwsA(isA<DataIntegrityError>()));
    });

    test('non-PCM codec, bit depth, rate, channels -> FormatMismatchError', () {
      expect(() => decodePcm16Wav(buildWav(audioFormat: 3), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
      expect(() => decodePcm16Wav(buildWav(bits: 8), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
      expect(() => decodePcm16Wav(buildWav(sampleRate: 44100), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
      expect(() => decodePcm16Wav(buildWav(channels: 3), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
    });

    test('unknown chunks and non-16 fmt size -> FormatMismatchError', () {
      expect(() => decodePcm16Wav(buildWav(fmtId: 'LIST'), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
      expect(() => decodePcm16Wav(buildWav(dataId: 'LIST'), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
      expect(() => decodePcm16Wav(buildWav(fmtSize: 18), streamId: 's'),
          throwsA(isA<FormatMismatchError>()));
    });

    test('declared size larger than actual file -> DataIntegrityError', () {
      expect(() => decodePcm16Wav(buildWav(truncateData: true), streamId: 's'),
          throwsA(isA<DataIntegrityError>()));
      expect(
          () => decodePcm16Wav(buildWav(declaredRiffSize: 9999), streamId: 's'),
          throwsA(isA<DataIntegrityError>()));
    });

    test('odd data size -> DataIntegrityError', () {
      // riffSize/file length stay consistent with an odd declared size:
      // buildWav writes 8 data bytes but declares 7.
      final wav = buildWav(declaredDataSize: 7, declaredRiffSize: 36 + 7);
      // Physical file is longer than declared -> still integrity failure,
      // but the odd-size check fires first in the implementation.
      expect(() => decodePcm16Wav(wav, streamId: 's'),
          throwsA(isA<DataIntegrityError>()));
    });

    test('declared data size over 2^31-1 -> BufferOverflowError', () {
      final wav = buildWav(declaredDataSize: 0x80000000);
      expect(() => decodePcm16Wav(wav, streamId: 's'),
          throwsA(isA<BufferOverflowError>()));
    });

    test('partial sample frame at end of data -> DataIntegrityError', () {
      // mono 16-bit with 6 data bytes is fine (3 frames); stereo with
      // 6 bytes leaves half a frame.
      final wav = buildWav(channels: 2, pcm16: [1, 2, 3]);
      expect(() => decodePcm16Wav(wav, streamId: 's'),
          throwsA(isA<DataIntegrityError>()));
    });
  });
}
