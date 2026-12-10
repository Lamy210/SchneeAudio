#!/usr/bin/env python3
"""Self-export TitaNet-Small .nemo -> ONNX with parity check (PoC tool).

Isolated PoC tooling only: NOT a product dependency and the exported
model must not be shipped without the license gate in
docs/investigation/titanet-self-export-2026-12-10.md.

Prerequisites (verified 2026-12-10 on macOS arm64, Python 3.12):
  pip install "torch>=2.0,<3" "nemo_toolkit[asr]" onnx onnxruntime
  (bare `nemo_toolkit` lacks hydra/lightning/librosa imports.)

Steps:
  1. restore_from the official NGC titanet-s.nemo (CPU)
  2. export with check_trace=True (ONNX Runtime verification inside)
  3. parity: same mel input through NeMo forward_for_export (post-
     export model) vs ONNX Runtime, for exact-length inputs. Note:
     export disables masked convolutions, so padded inputs
     (length < T, at any batch size) differ from the mask-ON
     reference (observed emb cosine 0.9977); feed T == length inputs.

Verified environment (2026-12-10): Python 3.12.16, torch 2.15.0,
nemo-toolkit 3.0.0 [asr], onnxruntime 1.24.1 / 1.32.0. Byte-identical
SHA reproduction is specific to this environment; other versions
may produce a different but parity-equivalent file. This script
checks parity for one exact-length case (case1 of the investigation
doc; cases 2/3 were measured with the /tmp working scripts).

Usage:
  python3 tool/export_titanet.py \
      --nemo /tmp/titanet_export/titanet-s.nemo \
      --out /tmp/titanet_export/titanet_self.onnx
"""

import argparse
import hashlib
import json
import os

import numpy as np


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--nemo", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--seed", type=int, default=0)
    args = ap.parse_args()

    import torch
    from nemo.collections.asr.models.label_models import (
        EncDecSpeakerLabelModel,
    )

    model = EncDecSpeakerLabelModel.restore_from(args.nemo, map_location="cpu")
    model.eval()

    rng = np.random.default_rng(args.seed)
    mel = torch.from_numpy(rng.standard_normal((1, 80, 300)).astype(np.float32))
    length = torch.tensor([300], dtype=torch.int64)

    model.export(
        args.out,
        input_example=(mel, length),
        check_trace=True,
    )
    print(f"exported {args.out} bytes={os.path.getsize(args.out)}")
    print(f"sha256={sha256_of(args.out)}")

    # Parity: post-export NeMo vs ONNX Runtime on identical mel.
    with torch.no_grad():
        _logits, embs = model.forward_for_export(mel, length)
    ref = embs.cpu().numpy().reshape(-1)

    import onnxruntime as ort

    sess = ort.InferenceSession(args.out, providers=["CPUExecutionProvider"])
    in_names = [i.name for i in sess.get_inputs()]
    out_names = [o.name for o in sess.get_outputs()]
    print(f"inputs={in_names} outputs={out_names}")
    feeds = {"audio_signal": mel.numpy(), "length": length.numpy()}
    outs = sess.run(None, feeds)
    got = None
    for name, arr in zip(out_names, outs):
        if name == "embs":
            got = np.asarray(arr).reshape(-1)
    assert got is not None, f"embs output missing in {out_names}"

    cos = float(np.dot(ref, got) / (np.linalg.norm(ref) * np.linalg.norm(got)))
    max_diff = float(np.max(np.abs(ref - got)))
    result = {"embsCosine": cos, "embsMaxAbsDiff": max_diff}
    print(json.dumps(result, indent=2))
    assert cos > 0.999999 and max_diff < 1e-4, result
    print("PARITY PASS (exact-length mel input)")


if __name__ == "__main__":
    main()
