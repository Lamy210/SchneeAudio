#!/usr/bin/env python3
"""FLAC/Opus lossless/lossy round-trip PoC (isolated, not shipped).

FLAC: PCM16 WAV -> flac -8 -> decode must be bit-identical.
Opus: encodes via opusenc if present, reports the OpusHead pre-skip
and the decode lag by correlation. Missing tools are reported as
NOT_AVAILABLE lines (never faked).

Usage (requires numpy + flac/opus-tools binaries when available):
  PYTHONPATH=/tmp/pylibs python3 poc/opus_flac_poc/roundtrip.py \
      --input-f32 /tmp/e2e_real4/input.f32
"""
import argparse
import shutil
import struct
import subprocess
import sys
import wave

import numpy as np


def write_pcm16_wav(path, samples_f32):
    pcm = np.clip(np.round(samples_f32 * 32768), -32768, 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(16000)
        w.writeframes(pcm.tobytes())
    return pcm


def read_pcm16_wav(path):
    with wave.open(path, "rb") as w:
        raw = w.readframes(w.getnframes())
    return np.frombuffer(raw, dtype="<i2").astype(np.float64)


def opus_preskip(path):
    data = open(path, "rb").read()
    idx = data.find(b"OpusHead")
    if idx < 0:
        return None
    # OpusHead: magic(8) version(1) channels(1) pre_skip(2 LE) ...
    return struct.unpack_from("<H", data, idx + 10)[0]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--input-f32", required=True)
    ap.add_argument("--workdir", default="/tmp/opus_flac_poc")
    args = ap.parse_args()
    import os

    os.makedirs(args.workdir, exist_ok=True)
    x = np.fromfile(args.input_f32, dtype="<f4")
    wav_in = os.path.join(args.workdir, "in.wav")
    pcm = write_pcm16_wav(wav_in, x)

    if shutil.which("flac"):
        fl = os.path.join(args.workdir, "in.flac")
        out = os.path.join(args.workdir, "decoded.wav")
        subprocess.run(["flac", "-8", "-f", "-o", fl, wav_in], check=True,
                       capture_output=True)
        subprocess.run(["flac", "-d", "-f", "-o", out, fl], check=True,
                       capture_output=True)
        back = np.frombuffer(
            open(out, "rb").read()[44:], dtype="<i2")[: len(pcm)]
        diff = int(np.max(np.abs(back.astype(np.int32) - pcm.astype(np.int32))))
        ratio = os.path.getsize(fl) / (len(pcm) * 2)
        print(f"FLAC roundtrip maxdiff={diff} ratio={ratio:.4f} "
              f"({'PASS' if diff == 0 else 'FAIL'})")
    else:
        print("FLAC NOT_AVAILABLE (install flac to run)")

    if shutil.which("opusenc") and shutil.which("opusdec"):
        op = os.path.join(args.workdir, "in.opus")
        dec = os.path.join(args.workdir, "opus_decoded.wav")
        subprocess.run(["opusenc", "--bitrate", "32", wav_in, op],
                       check=True, capture_output=True)
        subprocess.run(["opusdec", op, dec], check=True, capture_output=True)
        back = read_pcm16_wav(dec)
        print(f"OPUS pre_skip@48k={opus_preskip(op)} decoded_samples={len(back)}")
        # Correlation lag search on the middle 4096 samples.
        a = pcm[12000:16096].astype(np.float64)
        best = (0, -2.0)
        for lag in range(-64, 65):
            b = np.roll(back, -lag)[12000:16096].astype(np.float64)
            c = np.corrcoef(a[: len(b)], b[: len(a)])[0, 1]
            if c > best[1]:
                best = (lag, float(c))
        print(f"OPUS lag={best[0]} corr={best[1]:.4f}")
    else:
        print("OPUS NOT_AVAILABLE (install opus-tools to run)")


if __name__ == "__main__":
    main()
