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
/// Pipeline: optional pre-emphasis -> framing (optional center
/// padding / in-buffer window offset) -> windowing -> FFT (radix-2,
/// zero-padded to fftSize) -> power spectrum -> triangular mel
/// filterbank (HTK or Slaney scale, optional Slaney area norm) ->
/// either log10 power in dB with a top_db clamp (default) or natural
/// log with an additive epsilon and no clamp ([LogMelConfig.naturalLog],
/// the NeMo preprocessor convention).
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Window function applied to each frame.
enum MelWindow { hann, hamming }

/// Mel frequency scale for filter edges.
enum MelScale { htk, slaney }

/// Filterbank weight normalization.
enum MelFilterNorm { none, slaney }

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
  /// Ignored when [naturalLog] is true.
  final double topDb;

  /// Mel scale for the filter edges (default HTK, historical).
  final MelScale melScale;

  /// Filterbank normalization (default none, historical).
  final MelFilterNorm melNorm;

  /// Pre-emphasis coefficient applied before framing:
  /// y[0] = x[0], y[i] = x[i] - preemphasis * x[i-1]. 0 disables.
  final double preemphasis;

  /// Shift of the analysis window start within each frame, in
  /// samples (used with [centerPad] to reproduce torch.stft
  /// centering: pad fftSize/2 so the window start lands at
  /// frame*hop - fftSize/2 + offset in signal coordinates; with
  /// offset 56 and fftSize 512 the window centers on the hop grid).
  /// Must fit the FFT buffer (offset + frameLength <= fftSize).
  /// Magnitude spectrum is invariant to the in-buffer placement;
  /// this only shifts which samples each frame covers.
  /// shifts which samples each frame covers.
  final int frameOffsetSamples;

  /// When true, features are ln(power + [logEpsilon]) with no
  /// dynamic-range clamp (NeMo preprocessor convention).
  final bool naturalLog;

  /// Additive epsilon for [naturalLog] (NeMo uses 2^-24).
  final double logEpsilon;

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
    this.melScale = MelScale.htk,
    this.melNorm = MelFilterNorm.none,
    this.preemphasis = 0.0,
    this.frameOffsetSamples = 0,
    this.naturalLog = false,
    this.logEpsilon = 0.0,
  }) : fMax = fMax ?? sampleRate / 2;

  /// NeMo `AudioToMelSpectrogramPreprocessor` settings for
  /// TitaNet-Small at 16 kHz (from the checkpoint config):
  /// 25 ms window / 10 ms hop / n_fft 512 / 80 mels, symmetric Hann,
  /// torch.stft-style centering (pad 256, window offset 56),
  /// pre-emphasis 0.97, Slaney mel scale + area norm, ln(power+2^-24).
  /// Callers must still truncate to the valid frame count
  /// floor(N / hopLengthSamples) (centered framing yields extra
  /// tail frames that NeMo masks out).
  factory LogMelConfig.nemoTitaNet() {
    return const LogMelConfig(
      sampleRate: 16000,
      frameLengthSamples: 400,
      hopLengthSamples: 160,
      fftSize: 512,
      numMelFilters: 80,
      window: MelWindow.hann,
      centerPad: true,
      frameOffsetSamples: 56,
      preemphasis: 0.97,
      melScale: MelScale.slaney,
      melNorm: MelFilterNorm.slaney,
      naturalLog: true,
      logEpsilon: 5.960464477539063e-08, // 2^-24
    );
  }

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
    if (!preemphasis.isFinite) {
      throw ArgumentError.value(preemphasis, 'preemphasis', 'must be finite');
    }
    if (frameOffsetSamples < 0 ||
        frameOffsetSamples + frameLengthSamples > fftSize) {
      throw ArgumentError.value(
          frameOffsetSamples,
          'frameOffsetSamples',
          'must satisfy 0 <= offset and offset + frameLength <= fftSize '
              '(the window must fit the FFT buffer)');
    }
    if (naturalLog && !(logEpsilon > 0 && logEpsilon.isFinite)) {
      throw ArgumentError.value(
          logEpsilon, 'logEpsilon', 'must be > 0 when naturalLog is true');
    }
  }
}

/// HTK mel scale: mel(f) = 2595 * log10(1 + f/700).
double hzToMel(double hz) => 2595 * math.log(1 + hz / 700) / math.ln10;

/// Inverse HTK mel scale.
double melToHz(double mel) => 700 * (math.pow(10, mel / 2595) - 1).toDouble();

/// Slaney mel scale (librosa `htk=False`): linear below 1000 Hz
/// (200/3 Hz per mel), logarithmic above with 27 mel per ln(6.4)
/// decades factor (mel step = ln(6.4)/27).
double hzToMelSlaney(double hz) {
  const fSp = 200.0 / 3.0;
  const minLogHz = 1000.0;
  if (hz < minLogHz) return hz / fSp;
  final logStep = math.log(6.4) / 27.0;
  return minLogHz / fSp + math.log(hz / minLogHz) / logStep;
}

/// Inverse Slaney mel scale.
double melToHzSlaney(double mel) {
  const fSp = 200.0 / 3.0;
  const minLogHz = 1000.0;
  if (mel < minLogHz / fSp) return mel * fSp;
  final logStep = math.log(6.4) / 27.0;
  return minLogHz * math.exp((mel - minLogHz / fSp) * logStep);
}

double _hzToMel(double hz, MelScale scale) =>
    scale == MelScale.slaney ? hzToMelSlaney(hz) : hzToMel(hz);

double _melToHz(double mel, MelScale scale) =>
    scale == MelScale.slaney ? melToHzSlaney(mel) : melToHz(mel);

/// Center frequencies (Hz) of the triangular mel filters including
/// the two boundary points (length numMelFilters + 2).
Float64List melFilterEdges(LogMelConfig config) {
  config.validate();
  final melMin = _hzToMel(config.fMin, config.melScale);
  final melMax = _hzToMel(config.fMax, config.melScale);
  final edges = Float64List(config.numMelFilters + 2);
  for (var i = 0; i < edges.length; i++) {
    final mel = melMin + (melMax - melMin) * i / (config.numMelFilters + 1);
    edges[i] = _melToHz(mel, config.melScale);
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
/// Returns one Float32List (length numMelFilters) per frame.
/// Frame count with centerPad=false is
/// `1 + floor((len - frameLength) / hop)` when len >= frameLength,
/// else 0; centerPad=true pads fftSize/2 zeros on both sides first
/// (frameOffsetSamples shifts the window start). Callers needing
/// torch.stft/NeMo frame alignment must truncate to their valid
/// frame count (see LogMelConfig.nemoTitaNet).
///
/// Power uses |FFT|^2 on bins 0..fftSize/2 with triangular mel
/// filters (HTK or Slaney scale per config). Default log domain is
/// 10*log10(power) clamped to [globalMax - topDb, globalMax]
/// (silence yields the floor value everywhere); with
/// config.naturalLog the values are ln(power + logEpsilon) with no
/// clamp. The returned list is unmodifiable in both modes.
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
    if (config.melNorm == MelFilterNorm.slaney && right > left) {
      // librosa Slaney area normalization: 2 / (right - left).
      final enorm = 2.0 / (right - left);
      for (var b = 0; b < numBins; b++) {
        f[b] *= enorm;
      }
    }
    return f;
  });

  // Optional centering pad.
  final pad = config.centerPad ? config.fftSize ~/ 2 : 0;
  final paddedLength = samples.length + 2 * pad;
  double sampleAt(int i) {
    final idx = i - pad;
    if (idx < 0 || idx >= samples.length) return 0.0;
    if (config.preemphasis != 0.0 && idx > 0) {
      return samples[idx] - config.preemphasis * samples[idx - 1];
    }
    return samples[idx];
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
      re[i] = sampleAt(start + config.frameOffsetSamples + i) * window[i];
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
      if (config.naturalLog) {
        mel[m] = math.log(power + config.logEpsilon);
        zeroPower[m] = false;
        continue;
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
  if (config.naturalLog) {
    // No clamp in natural-log mode (values are ln(power+eps)).
    return List<Float32List>.unmodifiable(dbFrames);
  }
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
  return List<Float32List>.unmodifiable(frames);
}
