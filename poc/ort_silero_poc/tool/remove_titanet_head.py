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
    src, out = sys.argv[1], sys.argv[2]
    model = onnx.load(src)
    graph = model.graph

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

    keep_names = {n.name for n in keep_nodes}
    kept_nodes = [n for n in graph.node if n.name in keep_names]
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
    onnx.checker.check_model(new)
    onnx.save(new, out)
    digest = hashlib.sha256(open(out, "rb").read()).hexdigest()
    print(f"nodes {len(kept_nodes)}/{len(graph.node)} "
          f"inits {len(kept_inits)}/{len(graph.initializer)}")
    print(f"saved {out} bytes={os.path.getsize(out)} sha256={digest}")

    import onnxruntime as ort

    rng = np.random.default_rng(0)
    mel = rng.standard_normal((1, 80, 300)).astype(np.float32)
    feeds = {
        "audio_signal": mel,
        "length": np.array([300], dtype=np.int64),
    }
    full = ort.InferenceSession(src, providers=["CPUExecutionProvider"])
    head = ort.InferenceSession(out, providers=["CPUExecutionProvider"])
    print("headless outputs:", [(o.name, o.shape) for o in head.get_outputs()])
    _, emb_full = full.run(None, feeds)
    emb_head = head.run(None, feeds)[0]
    ref = emb_full.reshape(-1)
    got = emb_head.reshape(-1)
    cos = float(np.dot(ref, got) / (np.linalg.norm(ref) * np.linalg.norm(got)))
    print(f"embs cosine={cos} maxdiff={float(np.max(np.abs(ref - got)))}")


if __name__ == "__main__":
    main()
