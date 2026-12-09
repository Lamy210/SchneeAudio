/// PCM sample-format conversion and stereo downmix.
///
/// Rules (docs/design/dsp-pipeline.md Section 2):
/// - Int16 <-> Float32 and Int24 <-> Float32 go through normalized
///   float space with saturation and strict NaN/Inf rejection.
/// - Float32 -> Int16 saturation is asymmetric, matching WAV PCM16:
///   a non-negative value scales by 32767, a negative value by 32768.
///   (Consequently round-tripping 32767 through Float32 yields 32766;
///   this is the specified formula, not a bug.)
/// - Int16 <-> Int24 converts directly without float round-trip:
///   left/right shift by 8 bits.
/// - All PCM buffers are interpreted as little-endian byte order,
///   regardless of the backing TypedData subtype (contracts.dart
///   documents every SampleFormat as little-endian).
/// - Output AudioFrames get a new AudioFormat with formatRevision + 1;
///   sample rate is unchanged by conversion/downmix, so startPosition
///   is preserved.
library;

import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

FormatMismatchError _mismatch(String message, AudioFormat format) =>
    FormatMismatchError(
      message: message,
      streamId: format.streamId,
      formatRevision: format.formatRevision,
    );

void _throwIfNotFinite(double v, AudioFormat? format) {
  if (v.isNaN || v.isInfinite) {
    final message = 'non-finite float sample $v cannot be converted';
    throw format == null
        ? FormatMismatchError(message: message)
        : _mismatch(message, format);
  }
}

/// Decodes interleaved samples of [format] to normalized floats
/// (Int16: /32768, Int24: /8388608, Float32: as-is).
///
/// Finite Float32 values outside [-1.0, 1.0] pass through unchanged
/// (conversion to integer formats saturates them later); only
/// NaN/Inf are rejected with [FormatMismatchError].
Float32List decodeToFloat32(AudioFrame frame) {
  final format = frame.format;
  final data = frame.data;
  final bytes =
      ByteData.view(data.buffer, data.offsetInBytes, data.lengthInBytes);
  final totalSamples = frame.sampleCount * format.channelCount;
  final out = Float32List(totalSamples);
  switch (format.sampleFormat) {
    case SampleFormat.pcmInt16:
      for (var i = 0; i < totalSamples; i++) {
        out[i] = bytes.getInt16(i * 2, Endian.little) / 32768.0;
      }
    case SampleFormat.pcmInt24:
      for (var i = 0; i < totalSamples; i++) {
        final b0 = bytes.getUint8(i * 3);
        final b1 = bytes.getUint8(i * 3 + 1);
        final b2 = bytes.getUint8(i * 3 + 2);
        var v = b0 | (b1 << 8) | (b2 << 16);
        if (b2 & 0x80 != 0) {
          v -= 1 << 24; // sign extension
        }
        out[i] = v / 8388608.0;
      }
    case SampleFormat.pcmFloat32:
      for (var i = 0; i < totalSamples; i++) {
        final v = bytes.getFloat32(i * 4, Endian.little);
        _throwIfNotFinite(v, format);
        out[i] = v;
      }
  }
  return out;
}

/// Encodes normalized floats to [target] PCM bytes (little-endian).
///
/// Float inputs outside [-1.0, 1.0] saturate. NaN/Inf inputs throw
/// [FormatMismatchError]; pass a dummy format context via [frame]
/// for stream/revision association (only its identity fields are used).
TypedData encodeFromFloat32(Float32List samples, SampleFormat target,
    {required AudioFormat formatContext}) {
  final bps = bytesPerSample(target);
  final out = Uint8List(samples.length * bps);
  final view = ByteData.view(out.buffer);
  switch (target) {
    case SampleFormat.pcmInt16:
      for (var i = 0; i < samples.length; i++) {
        view.setInt16(
            i * 2, _floatToInt16(samples[i], formatContext), Endian.little);
      }
    case SampleFormat.pcmInt24:
      for (var i = 0; i < samples.length; i++) {
        final v = _floatToInt24(samples[i], formatContext);
        out[i * 3] = v & 0xFF;
        out[i * 3 + 1] = (v >> 8) & 0xFF;
        out[i * 3 + 2] = (v >> 16) & 0xFF;
      }
    case SampleFormat.pcmFloat32:
      for (var i = 0; i < samples.length; i++) {
        _throwIfNotFinite(samples[i], formatContext);
        view.setFloat32(i * 4, samples[i], Endian.little);
      }
  }
  return out;
}

// Rounding rule for float->int: Dart double.round(), i.e. half away
// from zero (0.5 -> 1, -0.5 -> -1 at the scaled integer step).
int _floatToInt16(double v, AudioFormat? format) {
  _throwIfNotFinite(v, format);
  final clamped = v.clamp(-1.0, 1.0);
  // Asymmetric saturation (Section 2.1): +full scale is 32767,
  // -full scale is -32768.
  final scaled = clamped >= 0 ? clamped * 32767.0 : clamped * 32768.0;
  return scaled.round().clamp(-32768, 32767).toInt();
}

int _floatToInt24(double v, AudioFormat? format) {
  _throwIfNotFinite(v, format);
  final clamped = v.clamp(-1.0, 1.0);
  // Asymmetric saturation, mirroring Int16: +8388607 / -8388608.
  final scaled = clamped >= 0 ? clamped * 8388607.0 : clamped * 8388608.0;
  return scaled.round().clamp(-8388608, 8388607).toInt();
}

/// Int16 samples -> normalized Float32 (value / 32768.0).
Float32List int16ToFloat32(Int16List samples) {
  final out = Float32List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    out[i] = samples[i] / 32768.0;
  }
  return out;
}

/// Normalized floats -> Int16 with asymmetric saturation.
/// Throws [FormatMismatchError] on NaN/Inf.
Int16List float32ToInt16(Float32List samples) {
  final out = Int16List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    out[i] = _floatToInt16(samples[i], null);
  }
  return out;
}

/// Packed 3-byte little-endian Int24 -> normalized Float32 (/8388608.0).
/// Throws [FormatMismatchError] if byte length is not a multiple of 3.
Float32List int24ToFloat32(Uint8List bytes) {
  if (bytes.length % 3 != 0) {
    throw FormatMismatchError(
        message: 'Int24 byte length must be a multiple of 3, '
            'got ${bytes.length}');
  }
  final out = Float32List(bytes.length ~/ 3);
  for (var i = 0; i < out.length; i++) {
    final b0 = bytes[i * 3];
    final b1 = bytes[i * 3 + 1];
    final b2 = bytes[i * 3 + 2];
    var v = b0 | (b1 << 8) | (b2 << 16);
    if (b2 & 0x80 != 0) {
      v -= 1 << 24;
    }
    out[i] = v / 8388608.0;
  }
  return out;
}

/// Normalized floats -> packed 3-byte little-endian Int24
/// (asymmetric saturation: +8388607 / -8388608).
Uint8List float32ToInt24(Float32List samples) {
  final out = Uint8List(samples.length * 3);
  for (var i = 0; i < samples.length; i++) {
    final v = _floatToInt24(samples[i], null);
    out[i * 3] = v & 0xFF;
    out[i * 3 + 1] = (v >> 8) & 0xFF;
    out[i * 3 + 2] = (v >> 16) & 0xFF;
  }
  return out;
}

/// Int16 -> Int24 by left shift of 8 bits (exact, no float round-trip).
Uint8List int16ToInt24(Int16List samples) {
  final out = Uint8List(samples.length * 3);
  for (var i = 0; i < samples.length; i++) {
    final v = samples[i] << 8;
    out[i * 3] = v & 0xFF;
    out[i * 3 + 1] = (v >> 8) & 0xFF;
    out[i * 3 + 2] = (v >> 16) & 0xFF;
  }
  return out;
}

/// Int24 -> Int16 by arithmetic right shift of 8 bits
/// (fraction dropped toward negative infinity, per Dart `>>`).
Int16List int24ToInt16(Uint8List bytes) {
  if (bytes.length % 3 != 0) {
    throw FormatMismatchError(
        message: 'Int24 byte length must be a multiple of 3, '
            'got ${bytes.length}');
  }
  final out = Int16List(bytes.length ~/ 3);
  for (var i = 0; i < out.length; i++) {
    final b0 = bytes[i * 3];
    final b1 = bytes[i * 3 + 1];
    final b2 = bytes[i * 3 + 2];
    var v = b0 | (b1 << 8) | (b2 << 16);
    if (b2 & 0x80 != 0) {
      v -= 1 << 24;
    }
    out[i] = v >> 8;
  }
  return out;
}

AudioFormat _nextFormat(AudioFormat from, SampleFormat to, int channels) =>
    AudioFormat(
      sampleRate: from.sampleRate,
      channelCount: channels,
      sampleFormat: to,
      streamId: from.streamId,
      formatRevision: from.formatRevision + 1,
    );

/// Converts [frame] to [target] sample format.
///
/// Same-format conversion returns [frame] unchanged (no copy).
/// Int16 <-> Int24 uses the direct shift path; conversions involving
/// Float32 go through normalized float space. Throws
/// [FormatMismatchError] on NaN/Inf float samples.
AudioFrame convertSampleFormat(AudioFrame frame, SampleFormat target) {
  final source = frame.format.sampleFormat;
  if (source == target) {
    // Identity path still validates float inputs: NaN/Inf samples are
    // never passed through silently. Out-of-range finite floats are
    // passed through unchanged (identity means identity); saturation
    // happens only when converting to an integer format.
    if (source == SampleFormat.pcmFloat32) {
      decodeToFloat32(frame); // throws FormatMismatchError on NaN/Inf
    }
    return frame;
  }
  final TypedData data;
  if (source == SampleFormat.pcmInt16 && target == SampleFormat.pcmInt24) {
    final bytes = ByteData.view(
        frame.data.buffer, frame.data.offsetInBytes, frame.data.lengthInBytes);
    final total = frame.sampleCount * frame.format.channelCount;
    final ints = Int16List(total);
    for (var i = 0; i < total; i++) {
      ints[i] = bytes.getInt16(i * 2, Endian.little);
    }
    data = int16ToInt24(ints);
  } else if (source == SampleFormat.pcmInt24 &&
      target == SampleFormat.pcmInt16) {
    final raw = Uint8List.view(
        frame.data.buffer, frame.data.offsetInBytes, frame.data.lengthInBytes);
    final ints = int24ToInt16(raw);
    // Encode little-endian explicitly so the result does not depend
    // on the host byte order of Int16List storage.
    final out = Uint8List(ints.length * 2);
    final view = ByteData.view(out.buffer);
    for (var i = 0; i < ints.length; i++) {
      view.setInt16(i * 2, ints[i], Endian.little);
    }
    data = out;
  } else {
    final floats = decodeToFloat32(frame);
    data = encodeFromFloat32(floats, target, formatContext: frame.format);
  }
  return AudioFrame(
    format: _nextFormat(frame.format, target, frame.format.channelCount),
    startPosition: frame.startPosition,
    data: data,
    sampleCount: frame.sampleCount,
  );
}

/// Downmixes a stereo frame to mono: `mono[n] = (L[n] + R[n]) / 2`
/// computed in Float32 normalized space (Section 2.2).
/// Throws [FormatMismatchError] unless the input is 2-channel.
AudioFrame downmixToMono(AudioFrame frame) {
  if (frame.format.channelCount != 2) {
    throw _mismatch(
        'downmixToMono requires 2 channels, got '
        '${frame.format.channelCount}',
        frame.format);
  }
  final floats = decodeToFloat32(frame);
  final mono = Float32List(frame.sampleCount);
  for (var i = 0; i < frame.sampleCount; i++) {
    mono[i] = (floats[i * 2] + floats[i * 2 + 1]) / 2.0;
  }
  final target = frame.format.sampleFormat;
  final data = encodeFromFloat32(mono, target, formatContext: frame.format);
  return AudioFrame(
    format: _nextFormat(frame.format, target, 1),
    startPosition: frame.startPosition,
    data: data,
    sampleCount: frame.sampleCount,
  );
}
