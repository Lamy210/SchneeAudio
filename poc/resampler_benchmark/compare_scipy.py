#!/usr/bin/env python3
"""Compare Pure Dart windowed-sinc vs SciPy resample_poly metrics.

Layers (kept separate):
- Tier A (matched coefficients): upfirdn with the identical
  prototype taps (Blackman sinc at the LCM grid), centered by
  LCM-rate slicing (no fractional-sample trim error), compared
  against the Dart product output (Float32).
- Tier B (defaults): scipy resample_poly default settings
  (Kaiser beta=5, half-length 10*max(up,down)) on float64 input,
  vs the Dart product. Window/length/compute all differ; this is a
  defaults-vs-defaults comparison, not a matched condition.

Fixtures are exported by
packages/schnee_audio_dsp/tool/export_resampler_fixtures.dart.
Amplitude estimation uses least-squares sin/cos fitting over the
interior (kernel-aware trim), not a bare Goertzel projection.

Usage:
  python3 poc/resampler_benchmark/compare_scipy.py [/tmp/schnee_cmp]
"""

import json
import math
import os
import sys

import numpy as np
from scipy.signal import resample_poly, upfirdn


def lsq_amp(x, rate, freq, trim):
    seg = x[trim : len(x) - trim]
    n = np.arange(trim, trim + len(seg))
    w = 2 * math.pi * freq * n / rate
    a = np.column_stack([np.cos(w), np.sin(w), np.ones_like(w)])
    coef, *_ = np.linalg.lstsq(a, seg, rcond=None)
    return float(math.hypot(coef[0], coef[1]))


def thdn_db(x, rate, freq, trim):
    seg = x[trim : len(x) - trim].astype(np.float64)
    n = np.arange(trim, trim + len(seg))
    w = 2 * math.pi * freq * n / rate
    a = np.column_stack([np.cos(w), np.sin(w), np.ones_like(w)])
    coef, *_ = np.linalg.lstsq(a, seg, rcond=None)
    fit = a @ coef
    resid = seg - fit
    fund_rms = float(np.sqrt(np.mean((fit - coef[2]) ** 2)))
    resid_rms = float(np.sqrt(np.mean(resid**2)))
    if fund_rms == 0:
        return -999.0
    return 20 * math.log10(resid_rms / fund_rms)


def alias_freq(freq, out_rate):
    f = freq % out_rate
    if f > out_rate / 2:
        f = out_rate - f
    return f


def matched_prototype(in_rate, out_rate, zc=32):
    """Prototype taps identical to the Dart kernel family.

    u = integer LCM-grid index, tau = u/up input samples,
    h[u] = sinc(u/M) * Blackman(u/(ZC*M)), u = -ZC*M..ZC*M (integer
    exact), then normalized PER PHASE (each tap-index-mod-up subset
    scaled to sum=up), mirroring the Dart coefficient cache exactly.
    (Global up/sum(h) normalization would differ by the per-phase
    weight-sum variation, ~1e-6 relative for upsampling ratios.)
    Returns (taps, L, up, down) with L = ZC*M (center tap index).
    """
    g = math.gcd(in_rate, out_rate)
    up, down = out_rate // g, in_rate // g
    m = max(up, down)
    L = zc * m
    u = np.arange(-L, L + 1, dtype=np.float64)
    # tau = u/up input samples; sinc(scale*tau) = sinc(u/M)
    x = u / (zc * m)
    win = 0.42 + 0.5 * np.cos(np.pi * x) + 0.08 * np.cos(2 * np.pi * x)
    win[np.abs(x) >= 1.0] = 0.0
    raw = np.sinc(u / m) * win
    h = raw.copy()
    # Per-phase DC normalization (mirrors the Dart coefficient cache):
    # in upfirdn(h, x, up, down) each output phase uses taps with
    # index == phase (mod up); scale each subset so its sum is 1,
    # making every phase's DC gain exactly 1 (upfirdn zero-stuffing
    # means each output sums only its phase's taps).
    for phase in range(up):
        idx = np.arange(phase, len(raw), up)
        ssum = raw[idx].sum()
        if ssum != 0:
            h[idx] = raw[idx] / ssum
    return h, L, up, down


def matched_resample(x64, in_rate, out_rate, zc=32):
    """Centered matched-coefficient resample (LCM slicing method).

    y_lcm = upfirdn(h, x, up, 1); centered output[n] = y_lcm[L + n*down],
    truncated to the Dart floor count. No fractional trim error.
    """
    h, L, up, down = matched_prototype(in_rate, out_rate, zc)
    y_lcm = upfirdn(h, x64, up, 1)
    floor_len = (len(x64) * up) // down
    idx = L + np.arange(floor_len) * down
    return y_lcm[idx]


CASE_FREQS = {
    "sine440_48k": 440.0,
    "sine7000_48k": 7000.0,
    "sine9000_48k": 9000.0,
    "sine19000_48k": 19000.0,
    "sine440_44100": 440.0,
}


def main() -> int:
    base = sys.argv[1] if len(sys.argv) > 1 else "/tmp/schnee_cmp"
    rows = []
    for name in sorted(CASE_FREQS):
        with open(os.path.join(base, f"{name}_meta.txt")) as f:
            in_rate, out_rate, n_in = (int(v) for v in f.read().split())
        x32 = np.fromfile(os.path.join(base, f"{name}_in.f32"), dtype="<f4")
        dart = np.fromfile(os.path.join(base, f"{name}_dart.f32"), dtype="<f4")
        x64 = x32.astype(np.float64)
        g = math.gcd(in_rate, out_rate)
        sp_def = resample_poly(x64, out_rate // g, in_rate // g)
        sp_match = matched_resample(x64, in_rate, out_rate)
        freq = CASE_FREQS[name]
        af = alias_freq(freq, out_rate)
        trim = max(500, len(dart) // 10)
        rows.append(
            {
                "case": name,
                "inRate": in_rate,
                "outRate": out_rate,
                "freq": freq,
                "aliasFreq": af,
                "dartAmp": lsq_amp(dart, out_rate, af, trim),
                "scipyDefaultAmp": lsq_amp(sp_def, out_rate, af, trim),
                "matchedAmp": lsq_amp(sp_match, out_rate, af, trim),
                "dartCount": int(len(dart)),
                "scipyDefaultCount": int(len(sp_def)),
                "matchedCount": int(len(sp_match)),
                "expectedFloorCount": (n_in * out_rate) // in_rate,
            }
        )
    # THD+N on the 440Hz cases (residual after fundamental fit).
    for name in ("sine440_48k", "sine440_44100"):
        with open(os.path.join(base, f"{name}_meta.txt")) as f:
            in_rate, out_rate, _n = (int(v) for v in f.read().split())
        x32 = np.fromfile(os.path.join(base, f"{name}_in.f32"), dtype="<f4")
        dart = np.fromfile(os.path.join(base, f"{name}_dart.f32"), dtype="<f4")
        x64 = x32.astype(np.float64)
        g = math.gcd(in_rate, out_rate)
        sp_def = resample_poly(x64, out_rate // g, in_rate // g)
        sp_match = matched_resample(x64, in_rate, out_rate)
        trim = max(500, len(dart) // 10)
        rows.append(
            {
                "case": name + "_THDN",
                "outRate": out_rate,
                "dartThdnDb": thdn_db(dart, out_rate, 440.0, trim),
                "scipyDefaultThdnDb": thdn_db(sp_def, out_rate, 440.0, trim),
                "matchedThdnDb": thdn_db(sp_match, out_rate, 440.0, trim),
            }
        )
    # Impulse case.
    meta = open(os.path.join(base, "impulse_48k_meta.txt")).read().split()
    in_rate, out_rate = int(meta[0]), int(meta[1])
    x32 = np.fromfile(os.path.join(base, "impulse_48k_in.f32"), dtype="<f4")
    dart = np.fromfile(os.path.join(base, "impulse_48k_dart.f32"), dtype="<f4")
    x64 = x32.astype(np.float64)
    g = math.gcd(in_rate, out_rate)
    sp_def = resample_poly(x64, out_rate // g, in_rate // g)
    sp_match = matched_resample(x64, in_rate, out_rate)
    rows.append(
        {
            "case": "impulse_48k",
            "inRate": in_rate,
            "outRate": out_rate,
            "dartPeakIndex": int(np.argmax(np.abs(dart))),
            "scipyPeakIndex": int(np.argmax(np.abs(sp_def))),
            "matchedPeakIndex": int(np.argmax(np.abs(sp_match))),
            "expectedIndex": round(1000 * out_rate / in_rate),
            "dartPeakAmp": float(np.max(np.abs(dart))),
            "scipyPeakAmp": float(np.max(np.abs(sp_def))),
            "matchedPeakAmp": float(np.max(np.abs(sp_match))),
            # Interior max/RMS difference Dart vs matched (same coeff).
            "dartVsMatchedMaxInteriorDiff": float(
                np.max(np.abs(dart[200:-200] - sp_match[200:-200].astype(np.float32)))
            ),
        }
    )
    print(json.dumps(rows, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
