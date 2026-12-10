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
///   (<= 3 within {16k,24k,48k}; max 441 for 16000 -> 44100, which is
///   44100/gcd(16000,44100)=44100/100),
///   so per-phase tap weights are cached (coefficient cache) and
///   reused for every output sample with that phase.
/// - Streaming ([PolyphaseResamplerStream]): output sample n is
///   emitted as soon as its right-side kernel taps have been received
///   (left-edge taps before the stream start are truncated, matching
///   offline edge handling);
///   [PolyphaseResamplerStream.flush] emits the remaining samples
///   with edge truncation + renormalization. Chunked processing is
///   bit-identical to the offline whole-buffer function.
/// - Timestamp delay is zero by construction (centered kernel); the
///   buffering latency is [PolyphaseResamplerStream.latencyInputSamples]
///   input samples. This differs from SpeexDSP's causal group delay,
///   which shifts timestamps and is recorded in TimeMap. A streaming
///   deployment must therefore not copy Speex's delay accounting.
/// - In the interior (at least the kernel half-width from the edges)
///   the kernel is symmetric (zero-phase, flat). At the edges the
///   kernel is truncated to available samples and renormalized,
///   which breaks symmetry and increases error (measured in tests).
///   For inputs shorter than the kernel, edge renormalization can
///   amplify peaks (measured worst case ~3.4x for a pathological
///   alternating pattern at 16k -> 48k); this is a documented
///   property, not a defect to be hidden.
/// - Rates are restricted to the P0 resample set (16k/24k/44.1k/48k). Non-finite
///   input samples are rejected. Total output count over a flushed
///   stream is exactly floor(totalIn * outRate / inRate).
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:schnee_audio_core/schnee_audio_core.dart';

import 'resampler_math.dart';

double _sinc(double x) {
  if (x == 0.0) return 1.0;
  final px = math.pi * x;
  return math.sin(px) / px;
}

double _blackman(double x) {
  // Blackman window on [-1, 1]: 0.42 + 0.5cos(pi x) + 0.08cos(2pi x).
  return 0.42 + 0.5 * math.cos(math.pi * x) + 0.08 * math.cos(2 * math.pi * x);
}

class _PhaseKernel {
  /// Tap offsets relative to floor(t), ascending.
  final Int32List offsets;

  /// Raw (unnormalized) weights aligned with [offsets]. Emission
  /// renormalizes by the sum over available taps, so no full-kernel
  /// weight sum is retained.
  final Float32List weights;

  _PhaseKernel(this.offsets, this.weights);
}

/// Streaming polyphase-family resampler with coefficient caching.
///
/// Feed input chunks via [process]; call [flush] at end of stream to
/// emit the tail (edge-truncated) and finalize the sample count.
/// After [flush], further [process] calls throw [StateError].
class PolyphaseResamplerStream {
  final int inRate;
  final int outRate;
  final int zeroCrossingsPerSide;

  final double _scale;
  final double _halfWidth;
  final Map<int, _PhaseKernel> _cache = {};

  // History of received samples with absolute indexing:
  // _history[i - _historyBase] is input sample i.
  final List<double> _history = [];
  int _historyBase = 0;

  int _totalIn = 0;
  int _nextOut = 0;
  bool _flushed = false;

  factory PolyphaseResamplerStream({
    required int inRate,
    required int outRate,
    int zeroCrossingsPerSide = 32,
  }) {
    if (!isSupportedResampleRate(inRate) || !isSupportedResampleRate(outRate)) {
      throw FormatMismatchError(
          message: 'unsupported sample-rate conversion $inRate -> $outRate');
    }
    if (zeroCrossingsPerSide <= 0 || zeroCrossingsPerSide > 1024) {
      throw ArgumentError.value(zeroCrossingsPerSide, 'zeroCrossingsPerSide',
          'must be in [1, 1024] (cost grows linearly with kernel width)');
    }
    return PolyphaseResamplerStream._(inRate, outRate, zeroCrossingsPerSide);
  }

  PolyphaseResamplerStream._(
      this.inRate, this.outRate, this.zeroCrossingsPerSide)
      : _scale = math.min(1.0, outRate / inRate),
        _halfWidth = zeroCrossingsPerSide / math.min(1.0, outRate / inRate);

  /// Input samples that must arrive before the first output can be
  /// emitted (buffering latency, not time shift). The first output
  /// needs kernel taps up to floor(halfWidth), i.e. this many
  /// received samples (indices 0..floor(halfWidth)).
  int get latencyInputSamples => _halfWidth.floor() + 1;

  int get totalInputSamples => _totalIn;
  int get totalOutputSamples => _nextOut;
  bool get isFlushed => _flushed;

  /// Number of distinct cached phase kernels (<= outRate/gcd).
  int get cachedPhaseCount => _cache.length;

  /// Input samples currently retained in history (bounded by the
  /// kernel width plus the current chunk; older samples are dropped
  /// by compaction, so long streams do not grow memory linearly).
  int get bufferedInputSamples => _history.length;

  _PhaseKernel _kernelForPhase(int phaseNumerator) {
    final cached = _cache[phaseNumerator];
    if (cached != null) return cached;
    final f = phaseNumerator / outRate;
    final dMin = (f - _halfWidth).ceil();
    final dMax = (f + _halfWidth).floor();
    final offsets = Int32List(dMax - dMin + 1);
    final weights = Float32List(dMax - dMin + 1);
    for (var d = dMin; d <= dMax; d++) {
      final dx = d - f;
      final w = _sinc(_scale * dx) * _blackman(dx / _halfWidth);
      offsets[d - dMin] = d;
      weights[d - dMin] = w;
    }
    final kernel = _PhaseKernel(offsets, weights);
    _cache[phaseNumerator] = kernel;
    return kernel;
  }

  double _sampleAt(int absoluteIndex) => _history[absoluteIndex - _historyBase];

  /// Emits output [_nextOut] using [kernel], or returns null if the
  /// full kernel is not yet available and [edgeTruncated] is false.
  double? _emitOne(bool edgeTruncated) {
    // Integer-exact position decomposition (no floating-point floor):
    // t = whole + phaseNumerator/outRate exactly.
    final whole = (_nextOut * inRate) ~/ outRate;
    final phaseNumerator = (_nextOut * inRate) % outRate;
    final kernel = _kernelForPhase(phaseNumerator);
    var acc = 0.0;
    var wsum = 0.0;
    for (var k = 0; k < kernel.offsets.length; k++) {
      final idx = whole + kernel.offsets[k];
      if (idx < 0) {
        continue; // before stream start: always edge-truncated
      }
      if (idx >= _totalIn) {
        if (!edgeTruncated) return null; // waits for more input
        continue;
      }
      final w = kernel.weights[k];
      acc += _sampleAt(idx) * w;
      wsum += w;
    }
    return wsum == 0.0 ? 0.0 : acc / wsum;
  }

  /// Appends a chunk and returns every output sample whose full
  /// kernel window is now available. Returns an empty list when the
  /// stream must wait for more input (or atRate == outRate is handled
  /// by straight emission after the first chunk).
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
    _history.addAll(chunk);
    _totalIn += chunk.length;

    final out = <double>[];
    while (true) {
      // Gate on the kernel's actual right-most tap (integer-exact),
      // not on a floating-point t+halfWidth estimate.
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
    return Float32List.fromList(out);
  }

  void _maybeCompact() {
    // Drop samples that no future output can reference. The next
    // output's leftmost tap is >= floor(t - halfWidth) for its exact
    // rational t, computed here in integer arithmetic.
    final neededFrom = ((_nextOut * inRate) ~/ outRate) - _halfWidth.ceil();
    if (neededFrom > _historyBase + 65536 && neededFrom > _historyBase) {
      final drop = neededFrom - _historyBase;
      _history.removeRange(0, drop);
      _historyBase += drop;
    }
  }

  /// Emits all remaining outputs (edge-truncated kernels) so the
  /// total output count equals floor(totalIn * outRate / inRate),
  /// then closes the stream. Idempotent: later calls return empty.
  Float32List flush() {
    if (_flushed) {
      return Float32List(0);
    }
    _flushed = true;
    final totalOut = resampledSampleCount(_totalIn, inRate, outRate);
    final out = <double>[];
    while (_nextOut < totalOut) {
      final v = _emitOne(true);
      out.add(v ?? 0.0);
      _nextOut++;
    }
    return Float32List.fromList(out);
  }
}

/// Resamples mono [input] from [inRate] to [outRate] (offline).
///
/// Implemented via [PolyphaseResamplerStream] + flush, so offline and
/// chunked streaming results are bit-identical for inRate != outRate by construction (identity-rate streaming differs by <=1 ULP; offline identity is an exact copy).
///
/// [zeroCrossingsPerSide] is the sinc kernel half-width in scaled
/// (cutoff-relative) zero crossings; larger values narrow the
/// transition band at linear cost in time. Default 32 (measured:
/// 48k->16k stopband at 9 kHz input ≈ -75 dB; see
/// docs/investigation/resampler-adoption-2026-12-10.md).
Float32List resampleFloat32WindowedSinc(
  Float32List input,
  int inRate,
  int outRate, {
  int zeroCrossingsPerSide = 32,
}) {
  final stream = PolyphaseResamplerStream(
    inRate: inRate,
    outRate: outRate,
    zeroCrossingsPerSide: zeroCrossingsPerSide,
  );
  if (input.isEmpty) {
    return Float32List(0);
  }
  if (inRate == outRate) {
    // Identity: validate finiteness and copy (streaming identity
    // differs by <=1 ULP through kernel renormalization; offline
    // identity is an exact copy by construction).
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
