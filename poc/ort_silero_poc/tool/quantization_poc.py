#!/usr/bin/env python3
"""Quantization / FP16 / EP comparison PoC for TitaNet (isolated).

Reproduces the attempts recorded in
docs/investigation/p1p2-technology-2026-12-10.md. Expected outcomes
on the verified environment (2026-12-10, macOS arm64, ORT 1.32):
- dynamic INT8/QUInt8: converts, but embedding cosine ~0.45-0.47 (FAIL)
- static INT8 (QOperator, calibrated): FAILS in quantizer
  (shape-inference/preprocess limitation on this graph)
- naive FP16: converts (size ~half) but ORT load FAILS on Cast types
- CoreML EP (fp32): loads, cosine ~1.0, slower than CPU on this host

Usage (all paths are /tmp assets, nothing is shipped):
  python3 tool/quantization_poc.py \
      --model /tmp/titanet_export/titanet_nohead.onnx \
      --calibration /tmp/frontend_parity2/embeddings_and_mels.npz
"""

import argparse
import os
import time

import numpy as np


def emb_cosine(sess_path, providers, feeds, ref):
    import onnxruntime as ort

    sess = ort.InferenceSession(sess_path, providers=providers)
    outs = sess.run(None, feeds)
    names = [o.name for o in sess.get_outputs()]
    emb = outs[names.index("embs")].reshape(-1).astype(np.float64)
    cos = float(emb @ ref / (np.linalg.norm(emb) * np.linalg.norm(ref)))
    return cos, float(np.max(np.abs(emb - ref)))


def timed(sess_path, providers, feeds, runs=20):
    import onnxruntime as ort

    sess = ort.InferenceSession(sess_path, providers=providers)
    for _ in range(3):
        sess.run(None, feeds)
    t0 = time.perf_counter()
    for _ in range(runs):
        sess.run(None, feeds)
    return (time.perf_counter() - t0) / runs * 1000


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--calibration", required=True)
    ap.add_argument("--out-dir", default="/tmp/titanet_export")
    args = ap.parse_args()
    os.makedirs(args.out_dir, exist_ok=True)

    z = np.load(args.calibration)
    mel_keys = [k for k in z.keys() if k.endswith("_nemo_mel")]
    mel = np.asarray(z[mel_keys[0]], dtype=np.float32).reshape(1, 80, -1)
    feeds = {
        "audio_signal": mel,
        "length": np.array([mel.shape[2]], dtype=np.int64),
    }

    import onnxruntime as ort

    ref_sess = ort.InferenceSession(
        args.model, providers=["CPUExecutionProvider"]
    )
    ref = ref_sess.run(None, feeds)[0].reshape(-1).astype(np.float64)

    # Dynamic quantization.
    from onnxruntime.quantization import QuantType, quantize_dynamic

    for wt, name in [(QuantType.QInt8, "qint8"), (QuantType.QUInt8, "quint8")]:
        out = os.path.join(args.out_dir, f"titanet_nohead_{name}.onnx")
        quantize_dynamic(args.model, out, weight_type=wt)
        cos, _ = emb_cosine(out, ["CPUExecutionProvider"], feeds, ref)
        print(f"dynamic {name}: bytes={os.path.getsize(out)} cosine={cos:.4f}")

    # Static INT8 with calibration (expected to fail on this graph).
    from onnxruntime.quantization import (
        CalibrationDataReader,
        QuantFormat,
        quantize_static,
    )

    class Reader(CalibrationDataReader):
        def __init__(self):
            self.idx = 0

        def get_next(self):
            if self.idx >= len(mel_keys):
                return None
            m = np.asarray(z[mel_keys[self.idx]], dtype=np.float32)
            self.idx += 1
            if m.ndim == 2:
                m = m.reshape(1, 80, -1)
            return {
                "audio_signal": m,
                "length": np.array([m.shape[2]], dtype=np.int64),
            }

        def rewind(self):
            self.idx = 0

    out = os.path.join(args.out_dir, "titanet_nohead_int8static.onnx")
    try:
        quantize_static(
            args.model,
            out,
            Reader(),
            quant_format=QuantFormat.QOperator,
            weight_type=QuantType.QInt8,
            activation_type=QuantType.QInt8,
        )
        cos, _ = emb_cosine(out, ["CPUExecutionProvider"], feeds, ref)
        print(f"static int8: bytes={os.path.getsize(out)} cosine={cos:.4f}")
    except Exception as e:  # noqa: BLE001
        print(f"static int8 FAILED: {type(e).__name__}: {str(e)[:200]}")

    # Naive FP16 (expected to fail loading).
    try:
        import onnx
        from onnxconverter_common import float16

        m16 = float16.convert_float_to_float16(
            onnx.load(args.model), keep_io_types=True
        )
        out16 = os.path.join(args.out_dir, "titanet_nohead_fp16.onnx")
        onnx.save(m16, out16)
        print(f"fp16 bytes={os.path.getsize(out16)}")
        cos, _ = emb_cosine(out16, ["CPUExecutionProvider"], feeds, ref)
        print(f"fp16 cosine={cos:.4f}")
    except Exception as e:  # noqa: BLE001
        print(f"fp16 FAILED: {type(e).__name__}: {str(e)[:200]}")

    # CoreML EP timing (host only; mobile EP remains NOT_RUN).
    if "CoreMLExecutionProvider" in ort.get_available_providers():
        try:
            ms = timed(
                args.model,
                ["CoreMLExecutionProvider", "CPUExecutionProvider"],
                feeds,
            )
            cos, _ = emb_cosine(
                args.model,
                ["CoreMLExecutionProvider", "CPUExecutionProvider"],
                feeds,
                ref,
            )
            print(f"fp32 CoreML: {ms:.1f} ms/run cosine={cos:.6f}")
        except Exception as e:  # noqa: BLE001
            print(f"CoreML FAILED: {type(e).__name__}: {str(e)[:200]}")


if __name__ == "__main__":
    main()
