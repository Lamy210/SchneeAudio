#!/usr/bin/env python3
"""Prepare a real-speech spliced E2E fixture from LibriSpeech dev-clean.

Selects utterances from two speakers (plus one mixed overlap region),
splices them into a 16 kHz mono timeline, and writes:
  - input.f32          float32 little-endian samples @16kHz
  - ground_truth.json  GT segments [{startSec,endSec,speaker}]

License basis: LibriSpeech is CC BY 4.0 (OpenSLR SLR12). This script
must be used with attribution and a change indication when the
derived fixture is shared; it is NOT redistributed by this repo
(the audio itself stays in /tmp, never committed).

Usage:
  tarball=/tmp/librispeech/dev-clean.tar.gz (downloaded separately)
  PYTHONPATH=/tmp/pylibs python3 poc/e2e_real/prep_librispeech.py \
      --tarball /tmp/librispeech/dev-clean.tar.gz --out /tmp/e2e_real
"""

import argparse
import json
import os
import random
import tarfile

import numpy as np
import soundfile as sf

SR = 16000


def list_speaker_files(tar, speaker):
    prefix = f"LibriSpeech/dev-clean/{speaker}/"
    names = [
        m.name
        for m in tar.getmembers()
        if m.name.startswith(prefix) and m.name.endswith(".flac")
    ]
    return sorted(names)


def read_flac(tar, name):
    member = tar.getmember(name)
    data = tar.extractfile(member).read()
    import io

    info = sf.info(io.BytesIO(data))
    assert info.samplerate == SR, (name, info.samplerate)
    audio, _sr = sf.read(io.BytesIO(data), dtype="float32")
    return audio


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tarball", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    rng = random.Random(args.seed)

    tar = tarfile.open(args.tarball, "r:gz")
    # Pick the two speakers with the most utterances (deterministic).
    from collections import Counter

    counts = Counter()
    for m in tar.getmembers():
        parts = m.name.split("/")
        if len(parts) >= 4 and parts[1] == "dev-clean":
            counts[parts[2]] += 1
    speakers = [s for s, _ in counts.most_common(2)]
    assert len(speakers) == 2, speakers
    spk_a, spk_b = speakers
    files_a = list_speaker_files(tar, spk_a)
    files_b = list_speaker_files(tar, spk_b)
    rng.shuffle(files_a)
    rng.shuffle(files_b)

    # Timeline plan (seconds): A, gap, B, gap, A, overlap(A+B), gap, B.
    # Each entry: (label, speaker, source, start_sec, max_dur_sec).
    plan = [
        ("A", spk_a, files_a[0], 0.5, 2.5),
        ("B", spk_b, files_b[0], 3.5, 2.5),
        ("A", spk_a, files_a[1], 6.5, 2.0),
        ("AB", None, (files_a[2], files_b[1]), 9.0, 1.5),
        ("B", spk_b, files_b[2], 11.5, 2.0),
    ]
    total_sec = 14.5
    timeline = np.zeros(int(SR * total_sec), dtype=np.float32)
    gt = []
    for label, spk, src, start_sec, max_dur in plan:
        start = int(start_sec * SR)
        if label == "AB":
            fa, fb = src
            a = read_flac(tar, fa)
            b = read_flac(tar, fb)
            n = min(len(a), len(b), int(SR * max_dur))
            mixed = (a[:n] + b[:n]) * 0.5
            timeline[start : start + n] = np.maximum(
                timeline[start : start + n], mixed
            )
            gt.append(
                {"speaker": "A", "startSec": start_sec, "endSec": start_sec + n / SR}
            )
            gt.append(
                {"speaker": "B", "startSec": start_sec, "endSec": start_sec + n / SR}
            )
        else:
            audio = read_flac(tar, src)
            n = min(len(audio), int(SR * max_dur))
            timeline[start : start + n] = audio[:n]
            gt.append(
                {"speaker": label, "startSec": start_sec, "endSec": start_sec + n / SR}
            )

    timeline.astype("<f4").tofile(os.path.join(args.out, "input.f32"))
    meta = {
        "speakers": {"A": spk_a, "B": spk_b},
        "sampleRate": SR,
        "durationSec": total_sec,
        "segments": gt,
        "license": "LibriSpeech CC BY 4.0 (OpenSLR SLR12); spliced derivative, "
        "attribution required, change: utterances concatenated with silence gaps",
    }
    with open(os.path.join(args.out, "ground_truth.json"), "w") as f:
        json.dump(meta, f, indent=2)
    print(f"wrote {args.out}/input.f32 speakers={spk_a},{spk_b} segments={len(gt)}")


if __name__ == "__main__":
    main()
