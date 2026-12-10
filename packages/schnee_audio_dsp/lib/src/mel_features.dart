/// Pure-Dart log-mel (Fbank) feature extraction.
///
/// This is the frontend a Dart-side embedding pipeline needs when the
/// model consumes mel features rather than waveforms (e.g. TitaNet
/// export input is mel + length; SpeechBrain ECAPA frontend is
/// Fbank + utterance mean normalization). Configuration is explicit
/// (no hidden library defaults): window type, FFT size, hop, mel
/// count, center padding, and dB clamping are all parameters with
/// documented defaults matching common references (25 ms window,
/// 10 ms hop at 16 kHz). Parity against a reference implementation
/// (NeMo/SpeechBrain config) must be established per model in PoC —
/// defaults here are a starting point, NOT a claimed match.
///
/// Pipeline: framing -> windowing -> FFT (radix-2, zero-padded to
/// fftSize) -> power spectrum -> HTK mel filterbank -> log10 power
/// in dB with a top_db clamp relative to the global maximum.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Window function applied to each frame.
enum MelWindow { hann, hamming }

/// Configuration for [computeLogMelSpectrogram].
class LogMelConfig {
  final int sampleRate;
  final int frameLengthSamples;
  final int hopLengthSamples;
  final int fftSize;
  final int numMelFilters;
  final double fMin;
  final double fMax;

  /// Window applied to the frameLengthSamples-long frame before the
  /// FFT (zero-padded on the right up to fftSize).
  final MelWindow window;

  /// When true, pad the signal with fftSize~/2 zeros on both sides
  /// before framing (torchaudio/SpeechBrain-style centering).
  final bool centerPad;

  /// Dynamic-range clamp in dB relative to the global maximum.
  final double topDb;

  const LogMelConfig({
    required this.sampleRate,
    this.frameLengthSamples = 400,
    this.hopLengthSamples = 160,
    this.fftSize = 512,
    this.numMelFilters = 80,
    this.fMin = 0.0,
    double? fMax,
    this.window = MelWindow.hann,
    this.centerPad = false,
    this.topDb = 80.0,
  }) : fMax = fMax ?? sampleRate / 2;

  void validate() {
    if (sampleRate <= 0) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'must be > 0');
    }
    if (window == MelWindow.hann && frameLengthSamples < 3) {
      throw ArgumentError.value(frameLengthSamples, 'frameLengthSamples',
          'Hann window needs at least 3 samples (length-2 window is all-zero)');
    }
    if (frameLengthSamples < 2 || frameLengthSamples > fftSize) {
      throw ArgumentError.value(frameLengthSamples, 'frameLengthSamples',
          'must be in [2, fftSize] (a 1-sample window is undefined)');
    }
    if (hopLengthSamples <= 0) {
      throw ArgumentError.value(
          hopLengthSamples, 'hopLengthSamples', 'must be > 0');
    }
    if (fftSize < 2 || (fftSize & (fftSize - 1)) != 0) {
      throw ArgumentError.value(
          fftSize, 'fftSize', 'must be a power of two >= 2');
    }
    if (numMelFilters <= 0) {
      throw ArgumentError.value(numMelFilters, 'numMelFilters', 'must be > 0');
    }
    if (!(fMin >= 0 && fMax > fMin && fMax <= sampleRate / 2)) {
      throw ArgumentError('require 0 <= fMin < fMax <= sampleRate/2, '
          'got fMin=$fMin fMax=$fMax sampleRate=$sampleRate');
    }
    if (!topDb.isFinite || topDb <= 0) {
      throw ArgumentError.value(topDb, 'topDb', 'must be finite and > 0');
    }
  }
}

/// HTK mel scale: mel(f) = 2595 * log10(1 + f/700).
double hzToMel(double hz) => 2595 * math.log(1 + hz / 700) / math.ln10;

/// Inverse HTK mel scale.
double melToHz(double mel) => 700 * (math.pow(10, mel / 2595) - 1).toDouble();

/// Center frequencies (Hz) of the triangular mel filters including
/// the two boundary points (length numMelFilters + 2).
Float64List melFilterEdges(LogMelConfig config) {
  config.validate();
  final melMin = hzToMel(config.fMin);
  final melMax = hzToMel(config.fMax);
  final edges = Float64List(config.numMelFilters + 2);
  for (var i = 0; i < edges.length; i++) {
    final mel = melMin + (melMax - melMin) * i / (config.numMelFilters + 1);
    edges[i] = melToHz(mel);
  }
  return edges;
}

Float64List _windowValues(int length, MelWindow window) {
  final w = Float64List(length);
  for (var i = 0; i < length; i++) {
    final phase = 2 * math.pi * i / (length - 1);
    w[i] = window == MelWindow.hann
        ? 0.5 - 0.5 * math.cos(phase)
        : 0.54 - 0.46 * math.cos(phase);
  }
  return w;
}

/// Iterative radix-2 FFT. [size] must be a power of two.
void _fft(Float64List re, Float64List im) {
  final n = re.length;
  // Bit-reversal permutation.
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * math.pi / len;
    final wre = math.cos(ang);
    final wim = math.sin(ang);
    for (var i = 0; i < n; i += len) {
      var cre = 1.0;
      var cim = 0.0;
      final half = len ~/ 2;
      for (var k = 0; k < half; k++) {
        final ure = re[i + k];
        final uim = im[i + k];
        final vre = re[i + k + half] * cre - im[i + k + half] * cim;
        final vim = re[i + k + half] * cim + im[i + k + half] * cre;
        re[i + k] = ure + vre;
        im[i + k] = uim + vim;
        re[i + k + half] = ure - vre;
        im[i + k + half] = uim - vim;
        final nre = cre * wre - cim * wim;
        cim = cre * wim + cim * wre;
        cre = nre;
      }
    }
  }
}

/// Computes log-mel spectrogram frames for mono [samples].
///
/// Returns one Float32List (length numMelFilters, dB values) per
/// frame. Frame count with centerPad=false is
/// `1 + floor((len - frameLength) / hop)` when len >= frameLength,
/// else 0. Power uses |FFT|^2 on bins 0..fftSize/2 with HTK
/// triangular mel filters; log domain is 10*log10(power) clamped to
/// [globalMax - topDb, globalMax] (silence yields the floor value
/// everywhere).
List<Float32List> computeLogMelSpectrogram(
  Float32List samples,
  LogMelConfig config,
) {
  config.validate();
  for (final v in samples) {
    if (v.isNaN || v.isInfinite) {
      throw ArgumentError.value(
          v, 'samples', 'must contain only finite values');
    }
  }
  final edges = melFilterEdges(config);
  final binHz = config.sampleRate / config.fftSize;
  // Filterbank weights [filter][bin].
  final numBins = config.fftSize ~/ 2 + 1;
  final filters = List<Float64List>.generate(config.numMelFilters, (m) {
    final f = Float64List(numBins);
    final left = edges[m];
    final center = edges[m + 1];
    final right = edges[m + 2];
    for (var b = 0; b < numBins; b++) {
      final hz = b * binHz;
      if (hz >= left && hz <= center && center > left) {
        f[b] = (hz - left) / (center - left);
      } else if (hz >= center && hz <= right && right > center) {
        f[b] = (right - hz) / (right - center);
      }
    }
    return f;
  });

  // Optional centering pad.
  final pad = config.centerPad ? config.fftSize ~/ 2 : 0;
  final paddedLength = samples.length + 2 * pad;
  double sampleAt(int i) {
    final idx = i - pad;
    return (idx < 0 || idx >= samples.length) ? 0.0 : samples[idx];
  }

  if (paddedLength < config.frameLengthSamples) {
    return const [];
  }
  final frameCount =
      1 + (paddedLength - config.frameLengthSamples) ~/ config.hopLengthSamples;
  final window = _windowValues(config.frameLengthSamples, config.window);

  final frames = <Float32List>[];
  var globalMaxDb = double.negativeInfinity;
  final dbFrames = <Float32List>[];
  final zeroMasks = <List<bool>>[];
  for (var frame = 0; frame < frameCount; frame++) {
    final start = frame * config.hopLengthSamples;
    final re = Float64List(config.fftSize);
    final im = Float64List(config.fftSize);
    for (var i = 0; i < config.frameLengthSamples; i++) {
      re[i] = sampleAt(start + i) * window[i];
    }
    _fft(re, im);
    final mel = Float32List(config.numMelFilters);
    final zeroPower = List<bool>.filled(config.numMelFilters, false);
    for (var m = 0; m < config.numMelFilters; m++) {
      var power = 0.0;
      final f = filters[m];
      for (var b = 0; b < numBins; b++) {
        if (f[b] == 0.0) continue;
        power += f[b] * (re[b] * re[b] + im[b] * im[b]);
      }
      final db = power <= 0 ? -100.0 : 10 * math.log(power) / math.ln10;
      mel[m] = db;
      zeroPower[m] = power <= 0;
      // The -100 sentinel for zero-power bins must not pollute the
      // global maximum: only real (power>0) bins count.
      if (power > 0 && db > globalMaxDb) globalMaxDb = db;
    }
    dbFrames.add(mel);
    zeroMasks.add(zeroPower);
  }
  final floorDb = globalMaxDb.isFinite ? globalMaxDb - config.topDb : -100.0;
  for (var fi = 0; fi < dbFrames.length; fi++) {
    final mel = dbFrames[fi];
    final zeroPower = zeroMasks[fi];
    for (var m = 0; m < mel.length; m++) {
      if (zeroPower[m] && globalMaxDb.isFinite) {
        mel[m] = floorDb;
      } else if (mel[m] < floorDb) {
        mel[m] = floorDb;
      }
    }
    frames.add(mel);
  }
  return frames;
}
