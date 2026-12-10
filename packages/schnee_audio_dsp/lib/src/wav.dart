/// PCM16 WAV subset encoding/decoding (P0 minimum subset).
///
/// Accepted files (docs/design/dsp-pipeline.md Section 3.1):
/// RIFF/WAVE, one 16-byte `fmt ` chunk (PCM format 1, 16 bits,
/// 1-2 channels, 16000/24000/48000 Hz), then one `data` chunk,
/// little-endian, and nothing else. Every other layout is rejected
/// with a structured error; unsupported formats are never implicitly
/// converted. The declared RIFF/data sizes must match the actual
/// byte length exactly, and data must hold whole sample frames.
///
/// The `byteRate` header field is ignored on read (redundant with
/// rate/channels/bits); `blockAlign` must equal channels*2.
/// Maximum data size is 2^31-1 bytes (Section 3.3 overflow guard);
/// the check runs before any buffer is sized from the header.
library;

import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'resampler_math.dart';

const int _headerBytes = 44;
const int _maxDataBytes = 0x7FFFFFFF;

FormatMismatchError _formatError(String message,
        {String? streamId, int? formatRevision}) =>
    FormatMismatchError(
        message: message, streamId: streamId, formatRevision: formatRevision);

DataIntegrityError _integrityError(String message,
        {String? streamId, int? formatRevision}) =>
    DataIntegrityError(
        message: message, streamId: streamId, formatRevision: formatRevision);

String _chunkId(ByteData bytes, int offset) => String.fromCharCodes([
      bytes.getUint8(offset),
      bytes.getUint8(offset + 1),
      bytes.getUint8(offset + 2),
      bytes.getUint8(offset + 3),
    ]);

bool _isChunk(ByteData bytes, int offset, String id) =>
    _chunkId(bytes, offset) == id;

/// Encodes [frame] as a canonical 44-byte-header PCM16 WAV.
///
/// Throws [FormatMismatchError] unless the frame is PCM16 with
/// 1-2 channels and a supported rate; [BufferOverflowError] if the
/// data would exceed the 2^31-1 byte guard.
Uint8List encodePcm16Wav(AudioFrame frame) {
  final format = frame.format;
  if (format.sampleFormat != SampleFormat.pcmInt16) {
    throw _formatError(
        'WAV PCM16 output requires pcmInt16 input, got '
        '${format.sampleFormat}',
        streamId: format.streamId,
        formatRevision: format.formatRevision);
  }
  if (format.channelCount != 1 && format.channelCount != 2) {
    throw _formatError(
        'WAV PCM16 output requires 1 or 2 channels, got '
        '${format.channelCount}',
        streamId: format.streamId,
        formatRevision: format.formatRevision);
  }
  if (!supportedWavSampleRates.contains(format.sampleRate)) {
    throw _formatError(
        'WAV PCM16 output requires a supported sample rate, got '
        '${format.sampleRate}',
        streamId: format.streamId,
        formatRevision: format.formatRevision);
  }
  final dataBytes = frame.data.lengthInBytes;
  // The RIFF size field covers header + data and must itself fit the
  // signed-32 guard, so the data budget is _maxDataBytes - 36.
  if (dataBytes > _maxDataBytes - 36) {
    throw BufferOverflowError(
      message: 'WAV data too large: $dataBytes bytes exceeds the '
          '${_maxDataBytes - 36} byte guard',
      streamId: format.streamId,
      formatRevision: format.formatRevision,
    );
  }

  // Copy through little-endian accessors so the bytes are LE regardless
  // of the backing TypedData subtype / host byte order.
  final totalSamples = frame.sampleCount * format.channelCount;
  final src =
      ByteData.view(frame.data.buffer, frame.data.offsetInBytes, dataBytes);
  final out = Uint8List(_headerBytes + dataBytes);
  final dst = ByteData.view(out.buffer);

  String tag(int offset, String s) {
    for (var i = 0; i < 4; i++) {
      dst.setUint8(offset + i, s.codeUnitAt(i));
    }
    return s;
  }

  tag(0, 'RIFF');
  dst.setUint32(4, 36 + dataBytes, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  dst.setUint32(16, 16, Endian.little); // fmt chunk size
  dst.setUint16(20, 1, Endian.little); // audioFormat = PCM
  dst.setUint16(22, format.channelCount, Endian.little);
  dst.setUint32(24, format.sampleRate, Endian.little);
  dst.setUint32(28, format.sampleRate * format.channelCount * 2,
      Endian.little); // byteRate
  dst.setUint16(32, format.channelCount * 2, Endian.little); // blockAlign
  dst.setUint16(34, 16, Endian.little); // bitsPerSample
  tag(36, 'data');
  dst.setUint32(40, dataBytes, Endian.little);
  for (var i = 0; i < totalSamples; i++) {
    dst.setInt16(_headerBytes + i * 2, src.getInt16(i * 2, Endian.little),
        Endian.little);
  }
  return out;
}

/// Decodes a PCM16 WAV in the P0 subset into an owned [AudioFrame]
/// (startPosition 0, `pcmInt16`, little-endian bytes).
///
/// Throws [FormatMismatchError] for unsupported codecs/rates/channels/
/// bit depths/layouts, [DataIntegrityError] for truncated or
/// size-inconsistent files, and [BufferOverflowError] when the
/// declared data size exceeds the 2^31-1 guard.
AudioFrame decodePcm16Wav(Uint8List bytes,
    {required String streamId, int formatRevision = 1}) {
  FormatMismatchError fmtErr(String m) =>
      _formatError(m, streamId: streamId, formatRevision: formatRevision);
  DataIntegrityError intErr(String m) =>
      _integrityError(m, streamId: streamId, formatRevision: formatRevision);

  if (bytes.length < 12) {
    throw intErr(
        'file_too_small: ${bytes.length} bytes cannot hold a WAV header');
  }
  final view = ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.length);
  if (!_isChunk(view, 0, 'RIFF') || !_isChunk(view, 8, 'WAVE')) {
    throw fmtErr('not_a_wav_file: missing RIFF/WAVE signature');
  }
  if (bytes.length < _headerBytes) {
    throw intErr(
        'file_too_small: ${bytes.length} bytes < $_headerBytes byte header');
  }
  if (!_isChunk(view, 12, 'fmt ')) {
    throw fmtErr(
        'unknown_chunk at offset 12: "${_chunkId(view, 12)}" (expected "fmt ")');
  }
  final fmtSize = view.getUint32(16, Endian.little);
  if (fmtSize != 16) {
    throw fmtErr('unsupported fmt chunk size $fmtSize (subset requires 16)');
  }
  final audioFormat = view.getUint16(20, Endian.little);
  if (audioFormat != 1) {
    throw fmtErr('unsupported_codec: audioFormat=$audioFormat (only PCM=1)');
  }
  final channels = view.getUint16(22, Endian.little);
  if (channels != 1 && channels != 2) {
    throw fmtErr('unsupported_channels: $channels (only 1 or 2)');
  }
  final sampleRate = view.getUint32(24, Endian.little);
  if (!supportedWavSampleRates.contains(sampleRate)) {
    throw fmtErr('unsupported_sample_rate: $sampleRate');
  }
  final bits = view.getUint16(34, Endian.little);
  if (bits != 16) {
    throw fmtErr('unsupported_bit_depth: $bits (only 16)');
  }
  final blockAlign = view.getUint16(32, Endian.little);
  if (blockAlign != channels * 2) {
    throw intErr(
        'size_mismatch: blockAlign=$blockAlign, expected ${channels * 2}');
  }
  if (!_isChunk(view, 36, 'data')) {
    throw fmtErr(
        'unknown_chunk at offset 36: "${_chunkId(view, 36)}" (expected "data")');
  }
  final dataSize = view.getUint32(40, Endian.little);
  // Overflow guard runs before the declared size is trusted for any
  // allocation or length comparison (Section 3.3).
  if (dataSize > _maxDataBytes) {
    throw BufferOverflowError(
      message: 'data_too_large: declared data size $dataSize exceeds '
          'the $_maxDataBytes byte guard',
      streamId: streamId,
      formatRevision: formatRevision,
    );
  }
  if (dataSize.isOdd) {
    throw intErr('odd_data_size: $dataSize');
  }
  final riffSize = view.getUint32(4, Endian.little);
  if (riffSize != 36 + dataSize || bytes.length != _headerBytes + dataSize) {
    throw intErr('size_mismatch: riffSize=$riffSize, dataSize=$dataSize, '
        'actualBytes=${bytes.length}');
  }
  if (dataSize % (channels * 2) != 0) {
    throw intErr('size_mismatch: dataSize=$dataSize is not a whole number of '
        'sample frames for $channels channel(s)');
  }
  // sublist indices are relative to this list view (offset already
  // accounted for by the ByteData view above).
  final data = bytes.sublist(_headerBytes, _headerBytes + dataSize);
  return AudioFrame(
    format: AudioFormat(
      sampleRate: sampleRate,
      channelCount: channels,
      sampleFormat: SampleFormat.pcmInt16,
      streamId: streamId,
      formatRevision: formatRevision,
    ),
    startPosition: 0,
    data: data,
    sampleCount: dataSize ~/ (channels * 2),
  );
}
