#!/usr/bin/env python3
"""Remove the classification (logits) head from a self-exported
TitaNet ONNX, keeping only the embs output subgraph.

Verified 2026-12-10: 40,211,183 -> 27,399,489 bytes (-32%), embs
bit-identical (cosine 1.0, maxdiff 0). Dynamic INT8 quantization of
the result was measured FAIL (emb cosine 0.47) and is not applied.

Usage:
  python3 tool/remove_titanet_head.py       /tmp/titanet_export/titanet_self.onnx       /tmp/titanet_export/titanet_nohead.onnx
"""
import copy
import hashlib
import os
import sys

import numpy as np
import onnx


def set_field(repeated, items):
    del repeated[:]
    repeated.extend(items)


def main():
    if len(sys.argv) != 3:
        print("usage: remove_titanet_head.py <src.onnx> <out.onnx>",
              file=sys.stderr)
        sys.exit(2)
    src, out = sys.argv[1], sys.argv[2]
    if os.path.abspath(src) == os.path.abspath(out):
        print("error: output path must differ from input path",
              file=sys.stderr)
        sys.exit(2)
    model = onnx.load(src)
    graph = model.graph
    out_names = [o.name for o in graph.output]
    if out_names.count("embs") != 1:
        print(f"error: expected exactly one 'embs' output, got {out_names}",
              file=sys.stderr)
        sys.exit(2)

    node_by_output = {}
    for node in graph.node:
        for name in node.output:
            node_by_output[name] = node

    visited = set()
    keep_nodes = []
    stack = ["embs"]
    while stack:
        tensor = stack.pop()
        if tensor in visited:
            continue
        visited.add(tensor)
        node = node_by_output.get(tensor)
        if node is None:
            continue
        keep_nodes.append(node)
        stack.extend(node.input)

    keep_ids = {id(n) for n in keep_nodes}
    kept_nodes = [n for n in graph.node if id(n) in keep_ids]
    kept_inits = [i for i in graph.initializer if i.name in visited]
    kept_outputs = [o for o in graph.output if o.name == "embs"]

    new = copy.deepcopy(model)
    ng = new.graph
    set_field(ng.node, kept_nodes)
    set_field(ng.initializer, kept_inits)
    set_field(ng.output, kept_outputs)
    set_field(
        ng.value_info, [v for v in ng.value_info if v.name != "logits"]
    )
    try:
        onnx.checker.check_model(new, full_check=True)
    except TypeError:
        onnx.checker.check_model(new)
    onnx.save(new, out)
    digest = hashlib.sha256(open(out, "rb").read()).hexdigest()
    print(f"nodes {len(kept_nodes)}/{len(graph.node)} "
          f"inits {len(kept_inits)}/{len(graph.initializer)}")
    print(f"saved {out} bytes={os.path.getsize(out)} sha256={digest}")

    import onnxruntime as ort

    rng = np.random.default_rng(0)
    full = ort.InferenceSession(src, providers=["CPUExecutionProvider"])
    head = ort.InferenceSession(out, providers=["CPUExecutionProvider"])
    print("headless outputs:", [(o.name, o.shape) for o in head.get_outputs()])
    full_out = {o.name: i for i, o in enumerate(full.get_outputs())}
    head_out = {o.name: i for i, o in enumerate(head.get_outputs())}
    if "embs" not in full_out or "embs" not in head_out:
        print("error: 'embs' output missing in full or headless model",
              file=sys.stderr)
        sys.exit(1)
    for frames in (300, 37):
        mel = rng.standard_normal((1, 80, frames)).astype(np.float32)
        feeds = {
            "audio_signal": mel,
            "length": np.array([frames], dtype=np.int64),
        }
        emb_full = full.run(None, feeds)[full_out["embs"]]
        emb_head = head.run(None, feeds)[head_out["embs"]]
        ref = emb_full.reshape(-1)
        got = emb_head.reshape(-1)
        cos = float(
            np.dot(ref, got) / (np.linalg.norm(ref) * np.linalg.norm(got))
        )
        maxdiff = float(np.max(np.abs(ref - got)))
        print(f"T={frames} embs cosine={cos} maxdiff={maxdiff}")
        if not (cos > 0.999999 and maxdiff < 1e-4):
            print("error: head removal parity FAILED", file=sys.stderr)
            sys.exit(1)
    print("PARITY PASS")


if __name__ == "__main__":
    main()
