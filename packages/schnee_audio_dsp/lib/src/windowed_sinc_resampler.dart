/// Experimental streaming windowed-sinc (polyphase-family) resampler.
///
/// Status: **first adoption candidate for P0** (ADR-010), pending the
/// formal adoption gate (measured frequency response + device
/// performance; see docs/design/lane-gates.md). SpeexDSP is excluded
/// from product candidates and retained only as a benchmark
/// comparison target. This implementation is measured against
/// analytic reference tests (alias suppression, sine preservation,
/// impulse position, sample counts).
///
/// Implementation notes:
/// - Direct convolution with a Blackman-windowed sinc kernel. For the
///   P0 rate set (16k/24k/44.1k/48k) the fractional phase of the output
///   position cycles with period L = outRate/gcd(inRate,outRate)
///   (<= 3 within {16k,24k,48k}; max 441 for 16000 -> 44100 =
///   44100/gcd(16000,44100) = 44100/100), so per-phase **normalized**
///   tap weights are cached (coefficient cache) and reused for every
///   output sample with that phase. Interior samples use the
///   normalized weights directly (no per-sample division); edge
///   samples renormalize by their partial weight sum.
/// - Edge denominator floor: when the available partial weight sum
///   magnitude is below half the available kernel fraction, the
///   denominator is clamped to that floor (sign-preserving). This
///   prevents extreme amplification when almost no kernel taps are
///   available, while leaving ordinary stream ends (about half the
///   kernel available, partial sum ≈ 0.5) on the exact
///   renormalization path, so DC is preserved at stream ends of long
///   signals (tested for all rate pairs). Short inputs shorter than
///   the kernel can still amplify peaks (measured worst case ~3.4x
///   on an alternating pattern, bounded by test at < 4x); this is a
///   documented property of edge renormalization, not hidden.
/// - Streaming ([PolyphaseResamplerStream]): output sample n is
///   emitted as soon as its right-side kernel taps have been received
///   (left-edge taps before the stream start are truncated, matching
///   offline edge handling); [PolyphaseResamplerStream.flush] emits
///   the remaining samples with edge truncation + renormalization.
///   Chunked processing is bit-identical to the offline function for
///   inRate != outRate. Identity rate (inRate == outRate) is a fast
///   path in BOTH paths: streaming returns exact copies immediately
///   with latency 1, and offline identity is an exact copy, so the
///   two identity paths are also bit-identical by construction.
/// - Timestamp delay is zero by construction (centered kernel); the
///   buffering latency is [PolyphaseResamplerStream.latencyInputSamples]
///   input samples. This differs from SpeexDSP's causal group delay,
///   which shifts timestamps and is recorded in TimeMap. A streaming
///   deployment must therefore not copy Speex's delay accounting.
/// - In the interior (at least the kernel half-width from the edges)
///   the kernel is symmetric (zero-phase, flat). At the edges the
///   kernel is truncated to available samples and renormalized,
///   which breaks symmetry and increases error (measured in tests).
///   (See the denominator-floor note above for short inputs.)
/// - Outputs are saturated to the finite Float32 range so finite
///   inputs can never produce Infinity outputs.
/// - History is a typed Float32List ring segment with compaction:
///   retention stays bounded (kernel width + compaction threshold)
///   regardless of stream length or chunk size (chunks are consumed
///   in slices). After [PolyphaseResamplerStream.flush] the history
///   and coefficient cache are released.
/// - Rates are restricted to the P0 resample set (16k/24k/44.1k/48k).
///   Non-finite input samples are rejected. Total output count over a
///   flushed stream is exactly floor(totalIn * outRate / inRate).
/// - No explicit SIMD is used (scalar Dart loops over typed lists);
///   vectorization by the VM is UNKNOWN and device RTF is NOT_RUN.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'resampler_math.dart';

/// Quality profiles trading kernel width (transition sharpness /
/// stopband suppression) against compute cost.
///
/// Measured on host for 48kHz -> 16kHz (see
/// docs/investigation/resampler-adoption-2026-12-10.md):
/// - fast (ZC=8): cheapest; stopband suppression weakest.
/// - speech (ZC=16): 9kHz alias ≈ -39dB.
/// - balanced (ZC=32, default): 9kHz alias ≈ -75dB, 7.5kHz passband 0.989.
/// - highQuality (ZC=64): 9kHz alias ≈ -90dB, ~2x balanced cost.
enum ResamplerQualityProfile {
  fast(8),
  speech(16),
  balanced(32),
  highQuality(64);

  /// Zero crossings per kernel side (half-width parameter).
  final int zeroCrossingsPerSide;
  const ResamplerQualityProfile(this.zeroCrossingsPerSide);
}

double _sinc(double x) {
  if (x == 0.0) return 1.0;
  final px = math.pi * x;
  return math.sin(px) / px;
}

double _blackman(double x) {
  // Blackman window on [-1, 1]: 0.42 + 0.5cos(pi x) + 0.08cos(2pi x).
  return 0.42 + 0.5 * math.cos(math.pi * x) + 0.08 * math.cos(2 * math.pi * x);
}

/// Largest finite Float32 value; outputs are saturated to this range.
const double _maxFiniteFloat32 = 3.4028234663852886e38;

class _PhaseKernel {
  /// Tap offsets relative to floor(t), ascending.
  final Int32List offsets;

  /// Normalized weights (raw weight / full-kernel weight sum, computed
  /// in double precision) aligned with [offsets]. Interior emission
  /// is a plain dot product; edge emission renormalizes by the
  /// partial sum of these weights.
  final Float64List weights;

  _PhaseKernel(this.offsets, this.weights);
}

/// Streaming polyphase-family resampler with coefficient caching.
///
/// Feed input chunks via [process]; call [flush] at end of stream to
/// emit the tail (edge-truncated) and finalize the sample count.
/// After [flush], further [process] calls throw [StateError] and all
/// retained buffers are released.
class PolyphaseResamplerStream {
  final int inRate;
  final int outRate;
  final int zeroCrossingsPerSide;

  final double _scale;
  final double _halfWidth;
  final Map<int, _PhaseKernel> _cache = {};

  // Typed history: _buf[0 .. _historyLength) holds samples whose
  // absolute indices start at _historyBase (rebased on compaction).
  Float32List _buf = Float32List(0);
  int _historyBase = 0;
  int _historyLength = 0;

  int _totalIn = 0;
  int _nextOut = 0;
  bool _flushed = false;

  factory PolyphaseResamplerStream({
    required int inRate,
    required int outRate,
    int zeroCrossingsPerSide = 32,
    ResamplerQualityProfile? profile,
  }) {
    if (!isSupportedResampleRate(inRate) || !isSupportedResampleRate(outRate)) {
      throw FormatMismatchError(
          message: 'unsupported sample-rate conversion $inRate -> $outRate');
    }
    if (profile != null && zeroCrossingsPerSide != 32) {
      throw ArgumentError('pass either profile or zeroCrossingsPerSide, '
          'not both (profile would silently override)');
    }
    final effectiveZc = profile?.zeroCrossingsPerSide ?? zeroCrossingsPerSide;
    if (effectiveZc <= 0 || effectiveZc > 1024) {
      throw ArgumentError.value(effectiveZc, 'zeroCrossingsPerSide',
          'must be in [1, 1024] (cost grows linearly with kernel width)');
    }
    return PolyphaseResamplerStream._(inRate, outRate, effectiveZc);
  }

  PolyphaseResamplerStream._(
      this.inRate, this.outRate, this.zeroCrossingsPerSide)
      : _scale = math.min(1.0, outRate / inRate),
        _halfWidth = zeroCrossingsPerSide / math.min(1.0, outRate / inRate);

  bool get _isIdentity => inRate == outRate;

  /// Input samples that must arrive before the first output can be
  /// emitted (buffering latency, not time shift). Identity rate is a
  /// fast path with latency 1.
  int get latencyInputSamples => _isIdentity ? 1 : _halfWidth.floor() + 1;

  int get totalInputSamples => _totalIn;
  int get totalOutputSamples => _nextOut;
  bool get isFlushed => _flushed;

  /// Number of distinct cached phase kernels (<= outRate/gcd).
  int get cachedPhaseCount => _cache.length;

  /// Input samples currently retained in history (bounded; older
  /// samples are dropped by compaction, so long streams do not grow
  /// memory linearly). Zero after [flush] (buffers released).
  int get bufferedInputSamples => _historyLength;

  _PhaseKernel _kernelForPhase(int phaseNumerator) {
    final cached = _cache[phaseNumerator];
    if (cached != null) return cached;
    final f = phaseNumerator / outRate;
    final dMin = (f - _halfWidth).ceil();
    final dMax = (f + _halfWidth).floor();
    final offsets = Int32List(dMax - dMin + 1);
    final raw = Float64List(dMax - dMin + 1);
    var sum = 0.0;
    for (var d = dMin; d <= dMax; d++) {
      final dx = d - f;
      final w = _sinc(_scale * dx) * _blackman(dx / _halfWidth);
      offsets[d - dMin] = d;
      raw[d - dMin] = w;
      sum += w;
    }
    final normalized = Float64List(raw.length);
    for (var i = 0; i < raw.length; i++) {
      normalized[i] = raw[i] / sum;
    }
    final kernel = _PhaseKernel(offsets, normalized);
    _cache[phaseNumerator] = kernel;
    return kernel;
  }

  double _sampleAt(int absoluteIndex) => _buf[absoluteIndex - _historyBase];

  void _appendSlice(Float32List slice) {
    final needed = _historyLength + slice.length;
    if (needed > _buf.length) {
      var newCap = _buf.isEmpty ? 1024 : _buf.length * 2;
      while (newCap < needed) {
        newCap *= 2;
      }
      final grown = Float32List(newCap);
      grown.setRange(0, _historyLength, _buf);
      _buf = grown;
    }
    _buf.setRange(_historyLength, needed, slice);
    _historyLength = needed;
  }

  void _maybeCompact() {
    // Drop samples that no future output can reference. The next
    // output's leftmost tap is >= floor(t - halfWidth) for its exact
    // rational t, computed here in integer arithmetic.
    final neededFrom = ((_nextOut * inRate) ~/ outRate) - _halfWidth.ceil();
    if (neededFrom > _historyBase + 65536 && neededFrom > _historyBase) {
      final drop = neededFrom - _historyBase;
      final remaining = _historyLength - drop;
      final shifted = Float32List(remaining)
        ..setRange(0, remaining, _buf, drop);
      _buf = shifted;
      _historyLength = remaining;
      _historyBase += drop;
    }
  }

  /// Emits output [_nextOut] using [kernel], or returns null if the
  /// full kernel is not yet available and [edgeTruncated] is false.
  /// Interior emission is a plain dot product over pre-normalized
  /// weights with no division; edge emission renormalizes by the
  /// partial sum with a ±0.5 denominator floor (see library doc).
  double? _emitOne(bool edgeTruncated) {
    final whole = (_nextOut * inRate) ~/ outRate;
    final phaseNumerator = (_nextOut * inRate) % outRate;
    final kernel = _kernelForPhase(phaseNumerator);
    var acc = 0.0;
    var wsum = 0.0;
    var sawEdge = false;
    var available = 0;
    for (var k = 0; k < kernel.offsets.length; k++) {
      final idx = whole + kernel.offsets[k];
      if (idx < 0 || idx >= _totalIn) {
        if (!edgeTruncated && idx >= _totalIn) return null;
        sawEdge = true;
        continue;
      }
      available++;
      final w = kernel.weights[k];
      acc += _sampleAt(idx) * w;
      wsum += w;
    }
    final double result;
    if (!sawEdge) {
      result = acc; // normalized weights already sum to ~1
    } else {
      // Denominator floor scaled by the available kernel fraction:
      // the floor only engages for heavily truncated kernels (short
      // inputs / extreme edges), so ordinary stream ends keep exact
      // DC renormalization while short-input amplification stays
      // bounded (see library doc).
      final denomFloor = 0.5 * (available / kernel.offsets.length);
      final denom = wsum.abs() < denomFloor
          ? (wsum.isNegative ? -denomFloor : denomFloor)
          : wsum;
      result = denom == 0.0 ? 0.0 : acc / denom;
    }
    return result.clamp(-_maxFiniteFloat32, _maxFiniteFloat32);
  }

  /// Appends a chunk and returns every output sample whose kernel
  /// taps have been received. Identity rate returns a copy of the
  /// chunk immediately. Chunks are consumed in slices so a single
  /// huge chunk neither retains unbounded history nor spikes memory
  /// beyond compaction bounds.
  Float32List process(Float32List chunk) {
    if (_flushed) {
      throw StateError('PolyphaseResamplerStream already flushed');
    }
    for (final v in chunk) {
      if (v.isNaN || v.isInfinite) {
        throw FormatMismatchError(
            message: 'non-finite input sample cannot be resampled');
      }
    }
    if (_isIdentity) {
      _totalIn += chunk.length;
      _nextOut += chunk.length;
      return Float32List.fromList(chunk);
    }

    final out = <double>[];
    const sliceSize = 8192;
    var pos = 0;
    while (pos < chunk.length) {
      final end = math.min(chunk.length, pos + sliceSize);
      final slice = Float32List.sublistView(chunk, pos, end);
      _appendSlice(slice);
      _totalIn += slice.length;
      pos = end;
      while (true) {
        final whole = (_nextOut * inRate) ~/ outRate;
        final phaseNumerator = (_nextOut * inRate) % outRate;
        final kernel = _kernelForPhase(phaseNumerator);
        final hiNeeded = whole + kernel.offsets.last;
        if (hiNeeded > _totalIn - 1) break;
        final v = _emitOne(false);
        if (v == null) break;
        out.add(v);
        _nextOut++;
      }
      _maybeCompact();
    }
    return Float32List.fromList(out);
  }

  /// Emits all remaining outputs (edge-truncated kernels) so the
  /// total output count equals floor(totalIn * outRate / inRate),
  /// then closes the stream and releases retained buffers.
  /// Idempotent: later calls return empty.
  Float32List flush() {
    if (_flushed) {
      return Float32List(0);
    }
    _flushed = true;
    final totalOut = resampledSampleCount(_totalIn, inRate, outRate);
    final out = <double>[];
    if (!_isIdentity) {
      while (_nextOut < totalOut) {
        final v = _emitOne(true);
        out.add(v ?? 0.0);
        _nextOut++;
      }
    }
    // Release retained memory: a flushed stream retains nothing.
    _buf = Float32List(0);
    _historyLength = 0;
    _historyBase = 0;
    _cache.clear();
    return Float32List.fromList(out);
  }
}

/// Resamples mono [input] from [inRate] to [outRate] (offline).
///
/// Implemented via [PolyphaseResamplerStream] + flush, so offline and
/// chunked streaming results are bit-identical for inRate != outRate
/// by construction. Identity rate is an exact copy after finiteness
/// validation. [profile] selects a quality profile's kernel width
/// when given (overrides [zeroCrossingsPerSide]).
Float32List resampleFloat32WindowedSinc(
  Float32List input,
  int inRate,
  int outRate, {
  int zeroCrossingsPerSide = 32,
  ResamplerQualityProfile? profile,
}) {
  final stream = PolyphaseResamplerStream(
    inRate: inRate,
    outRate: outRate,
    zeroCrossingsPerSide: zeroCrossingsPerSide,
    profile: profile,
  );
  if (input.isEmpty) {
    return Float32List(0);
  }
  if (inRate == outRate) {
    for (final v in input) {
      if (v.isNaN || v.isInfinite) {
        throw FormatMismatchError(
            message: 'non-finite input sample cannot be resampled');
      }
    }
    return Float32List.fromList(input);
  }
  final parts = <Float32List>[
    stream.process(input),
    stream.flush(),
  ];
  final total = parts.fold<int>(0, (a, p) => a + p.length);
  final out = Float32List(total);
  var offset = 0;
  for (final part in parts) {
    out.setRange(offset, offset + part.length, part);
    offset += part.length;
  }
  return out;
}
