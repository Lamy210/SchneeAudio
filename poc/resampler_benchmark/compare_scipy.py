#!/usr/bin/env python3
"""Compare Pure Dart windowed-sinc vs SciPy resample_poly metrics.

Reads fixtures exported by
packages/schnee_audio_dsp/tool/export_resampler_fixtures.dart and
prints a metrics table (passband amplitude, alias amplitude,
impulse peak position, output counts). This is a host comparison
tool only; it is not part of the SDK.

Usage:
  python3 poc/resampler_benchmark/compare_scipy.py [/tmp/schnee_cmp]
"""

import json
import math
import os
import sys

import numpy as np
from scipy.signal import resample_poly


def amp_at(x, rate, freq, trim_ratio=0.1):
    trim = int(len(x) * trim_ratio)
    seg = x[trim : len(x) - trim]
    n = np.arange(len(seg))
    # Goertzel against the trimmed segment index base is irrelevant
    # for magnitude; use local indices.
    w = 2 * math.pi * freq * n / rate
    re = float(np.dot(seg, np.cos(w)))
    im = float(-np.dot(seg, np.sin(w)))
    return 2 * math.hypot(re, im) / len(seg)


def alias_freq(freq, out_rate):
    f = freq % out_rate
    if f > out_rate / 2:
        f = out_rate - f
    return f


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
        x = np.fromfile(os.path.join(base, f"{name}_in.f32"), dtype="<f4")
        dart = np.fromfile(os.path.join(base, f"{name}_dart.f32"), dtype="<f4")
        g = math.gcd(in_rate, out_rate)
        # scipy resample_poly(window) aligns the first sample (its
        # output for ratio up/down applied to the whole signal).
        sp = resample_poly(x, out_rate // g, in_rate // g).astype(np.float32)
        freq = CASE_FREQS[name]
        af = alias_freq(freq, out_rate)
        rows.append(
            {
                "case": name,
                "inRate": in_rate,
                "outRate": out_rate,
                "freq": freq,
                "aliasFreq": af,
                "dartAmp": amp_at(dart, out_rate, af),
                "scipyAmp": amp_at(sp, out_rate, af),
                "dartCount": int(len(dart)),
                "scipyCount": int(len(sp)),
                "expectedFloorCount": (n_in * out_rate) // in_rate,
            }
        )
    # Impulse case: peak position (zero-phase expectation differs:
    # scipy resample_poly is also centered (zero-phase) by design).
    meta = open(os.path.join(base, "impulse_48k_meta.txt")).read().split()
    in_rate, out_rate = int(meta[0]), int(meta[1])
    x = np.fromfile(os.path.join(base, "impulse_48k_in.f32"), dtype="<f4")
    dart = np.fromfile(os.path.join(base, "impulse_48k_dart.f32"), dtype="<f4")
    g = math.gcd(in_rate, out_rate)
    sp = resample_poly(x, out_rate // g, in_rate // g)
    rows.append(
        {
            "case": "impulse_48k",
            "inRate": in_rate,
            "outRate": out_rate,
            "dartPeakIndex": int(np.argmax(np.abs(dart))),
            "scipyPeakIndex": int(np.argmax(np.abs(sp))),
            "expectedIndex": round(1000 * out_rate / in_rate),
            "dartPeakAmp": float(np.max(np.abs(dart))),
            "scipyPeakAmp": float(np.max(np.abs(sp))),
        }
    )
    print(json.dumps(rows, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
