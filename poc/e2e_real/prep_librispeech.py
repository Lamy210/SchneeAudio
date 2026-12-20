"""Prepare real-speech spliced E2E fixtures from LibriSpeech dev-clean.

Selects the N speakers with the most utterances (deterministic),
splices truncated utterances into a 16 kHz mono timeline with:
- round-robin turns (2 turns per speaker by default)
- one short (0.5s) backchannel-style turn for the last speaker
- one mixed overlap region (speakers 1+2, 1.5s)
- optional additive white noise at a declared SNR

Writes input.f32 (float32 LE @16kHz) and ground_truth.json.

License basis: LibriSpeech is CC BY 4.0 (OpenSLR SLR12). When a
derived fixture is shared, attribution and a change indication are
required; the audio itself stays outside the repo (never committed).

This is spliced read speech: pipeline-mechanics and regression
evidence, NOT natural meeting DER. Real meeting evaluation remains
BLOCKED on licensed meeting data (see docs/investigation/
speaker-embedding-2026-12-10.md).

Usage:
  PYTHONPATH=/tmp/pylibs python3 poc/e2e_real/prep_librispeech.py \
      --tarball /tmp/librispeech/dev-clean.tar.gz --out /tmp/e2e_real4 \
      --speakers 4 [--noise-snr-db 10] [--seed 42]
"""

import argparse
import io
import json
import os
import random
import tarfile
from collections import Counter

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
    info = sf.info(io.BytesIO(data))
    assert info.samplerate == SR, (name, info.samplerate)
    audio, _sr = sf.read(io.BytesIO(data), dtype="float32")
    return audio


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tarball", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--speakers", type=int, default=2)
    ap.add_argument(
        "--exclude-speakers",
        default="",
        help="comma-separated speaker ids that must not be selected "
        "(disjointness assert against calibration speakers)",
    )
    ap.add_argument(
        "--speaker-offset",
        type=int,
        default=0,
        help="skip this many top-ranked speakers (holdout fixtures "
        "disjoint from calibration speakers)",
    )
    ap.add_argument("--turns-per-speaker", type=int, default=2)
    ap.add_argument("--noise-snr-db", type=float, default=None)
    ap.add_argument(
        "--reverb-rt60",
        type=float,
        default=None,
        help="if set, convolve a synthetic exponential-decay noise "
        "room impulse response with this RT60 (seconds)",
    )
    args = ap.parse_args()
    if args.speaker_offset < 0:
        ap.error("--speaker-offset must be >= 0")
    if args.speakers <= 0:
        ap.error("--speakers must be > 0")
    os.makedirs(args.out, exist_ok=True)
    rng = random.Random(args.seed)
    np_rng = np.random.default_rng(args.seed)

    with tarfile.open(args.tarball, "r:gz") as tar:
        members = tar.getmembers()
    counts = Counter()
    for m in members:
        parts = m.name.split("/")
        if (
            len(parts) >= 4
            and parts[1] == "dev-clean"
            and m.name.endswith(".flac")
        ):
            counts[parts[2]] += 1
    # Deterministic: most utterances first, ties by speaker id ascending.
    ranked = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))
    speaker_ids = [
        s
        for s, _ in ranked[
            args.speaker_offset : args.speaker_offset + args.speakers
        ]
    ]
    excluded = {x for x in args.exclude_speakers.split(",") if x}
    leaked = excluded.intersection(speaker_ids)
    assert not leaked, f"excluded speakers leaked into selection: {leaked}"
    assert len(speaker_ids) == args.speakers, (
        f"requested {args.speakers} speakers at offset "
        f"{args.speaker_offset}, got {len(speaker_ids)}: {speaker_ids}"
    )
    labels = [chr(ord("A") + i) for i in range(args.speakers)]

    pools = {}
    for label, spk in zip(labels, speaker_ids):
        files = list_speaker_files(tar, spk)
        rng.shuffle(files)
        pools[label] = list(files)

    def next_audio(label, max_sec):
        assert pools[label], f"ran out of utterances for speaker {label}"
        audio = read_flac(tar, pools[label].pop())
        return audio[: int(SR * max_sec)]

    # Build the turn plan first so the timeline length is exact.
    plan = []  # (labels_tuple, dur_sec)
    for _round in range(args.turns_per_speaker):
        for label in labels:
            plan.append(((label,), 2.0))
    plan.append(((labels[-1],), 0.5))  # short backchannel-style turn
    if args.speakers >= 2:
        plan.append(((labels[0], labels[1]), 1.5))  # overlap region
    plan.append(((labels[0],), 2.0))

    gap_sec = 0.5
    total_sec = 0.5 + sum(d for _, d in plan) + gap_sec * len(plan)
    timeline = np.zeros(int(SR * total_sec), dtype=np.float32)
    gt = []
    cursor = 0.5
    for turn_labels, dur in plan:
        start = int(cursor * SR)
        if len(turn_labels) == 1:
            audio = next_audio(turn_labels[0], dur)
            n = len(audio)
            timeline[start : start + n] = audio
            gt.append(
                {
                    "speaker": turn_labels[0],
                    "startSec": cursor,
                    "endSec": cursor + n / SR,
                }
            )
        else:
            parts = [next_audio(label, dur) for label in turn_labels]
            n = min(len(a) for a in parts)
            mixed = sum(a[:n] for a in parts)
            # The overlap slot is a silence gap in the plan, so a
            # plain assignment is the true mix (np.maximum against
            # zeros would half-wave-rectify the mix).
            timeline[start : start + n] = mixed * 0.5
            for label in turn_labels:
                gt.append(
                    {
                        "speaker": label,
                        "startSec": cursor,
                        "endSec": cursor + n / SR,
                    }
                )
        cursor += dur + gap_sec

    noise_meta = None
    if args.noise_snr_db is not None:
        # SNR basis: global timeline RMS (silence gaps included).
        # The active-speech SNR is shallower; both are recorded.
        rms = float(np.sqrt(np.mean(timeline.astype(np.float64) ** 2)))
        sigma = rms / (10 ** (args.noise_snr_db / 20.0))
        active_mask = np.zeros(timeline.shape, dtype=bool)
        for seg in gt:
            a = int(seg["startSec"] * SR)
            b = int(seg["endSec"] * SR)
            active_mask[a:b] = True
        active_rms = float(
            np.sqrt(np.mean(timeline[active_mask].astype(np.float64) ** 2))
        )
        noise = np_rng.normal(0.0, sigma, size=timeline.shape).astype(np.float32)
        timeline = timeline + noise
        noise_meta = {
            "snrDbBasis": "global timeline RMS (incl. silence gaps)",
            "nominalSnrDb": args.noise_snr_db,
            "activeRegionSnrDb": 20.0 * float(np.log10(active_rms / sigma))
            if sigma > 0
            else None,
            "sigma": sigma,
        }

    reverb_meta = None
    if args.reverb_rt60 is not None:
        if args.reverb_rt60 <= 0:
            ap.error("--reverb-rt60 must be positive")
        # Synthetic RIR: direct tap (overwritten, coefficient 1.0
        # before normalization) + exponentially decaying noise tail
        # scaled to a direct-to-reverberant energy ratio (DRR) of
        # +6 dB, then energy-normalized. Amplitude decays 60 dB at
        # RT60. Controlled degradation condition, not a measured room.
        # NOTE: physical tails extend beyond GT segment ends; GT is
        # unchanged by convention (collar-0 scoring counts tails as
        # boundary/FA energy). Noise, if any, is added BEFORE reverb,
        # so a nominal SNR is transformed by the convolution.
        import hashlib

        from scipy.signal import fftconvolve

        rt60 = args.reverb_rt60
        drr_db = 6.0
        ir_len = int(SR * rt60)
        t = np.arange(ir_len) / SR
        decay = np.exp(-6.907755 * t / rt60)
        tail = np_rng.standard_normal(ir_len).astype(np.float64) * decay
        tail[0] = 0.0
        direct = 1.0
        tail_energy = direct**2 / (10 ** (drr_db / 10.0))
        tail *= float(np.sqrt(tail_energy / np.sum(tail**2)))
        ir = tail
        ir[0] = direct
        ir32 = (ir / float(np.sqrt(np.sum(ir**2)))).astype(np.float32)
        wet = fftconvolve(timeline, ir32)[: len(timeline)].astype(np.float32)
        timeline = wet
        reverb_meta = {
            "rt60Sec": rt60,
            "drrDb": drr_db,
            "directCoeffAfterNorm": float(ir32[0]),
            "seed": args.seed,
            "rirSha256": hashlib.sha256(ir32.tobytes()).hexdigest(),
            "method": "synthetic exp-decay noise RIR, direct tap overwritten, tail scaled to DRR, energy-normalized",
            "gtNote": "GT unchanged by convention; reverb tails extend beyond segment ends",
            "tailTruncatedAtFileEnd": True,
        }

    timeline.astype("<f4").tofile(os.path.join(args.out, "input.f32"))
    meta = {
        "speakers": dict(zip(labels, speaker_ids)),
        "sampleRate": SR,
        "durationSec": total_sec,
        "segments": gt,
        "noise": noise_meta,
        "reverb": reverb_meta,
        "license": "LibriSpeech CC BY 4.0 (OpenSLR SLR12, https://www.openslr.org/12/); "
        "spliced derivative. Attribution: LibriSpeech corpus (Panayotov et al., "
        "OpenSLR SLR12). Changes: utterances truncated at the start of the "
        "timeline plan, concatenated with silence gaps, one overlap region "
        "created by mixing two utterances at 0.5 gain each, optional additive "
        "white noise (see noise metadata), optional synthetic reverb "
        "convolution (see reverb metadata).", 
    }
    with open(os.path.join(args.out, "ground_truth.json"), "w") as f:
        json.dump(meta, f, indent=2)
    print(
        f"wrote {args.out}/input.f32 speakers={speaker_ids} "
        f"segments={len(gt)} duration={total_sec:.1f}s noise={noise_meta} "
        f"reverb={reverb_meta}"
    )


if __name__ == "__main__":
    main()
