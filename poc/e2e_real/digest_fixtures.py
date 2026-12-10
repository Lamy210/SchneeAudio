#!/usr/bin/env python3
"""Compute/verify SHA-256 digests for eval fixtures and models.

Usage:
  python3 poc/e2e_real/digest_fixtures.py           # print manifest JSON
  python3 poc/e2e_real/digest_fixtures.py --check   # compare vs committed
      poc/e2e_real/fixture-digests.json (exit 1 on mismatch)

All inputs live outside the repo (/tmp/...); digests pin them so a
regenerated fixture or substituted model is detected immediately.
Missing files are reported as MISSING, never skipped silently.
"""

import argparse
import hashlib
import json
import os
import sys

FIXTURES = [
    "e2e_real",
    "e2e_real4",
    "e2e_real8",
    "e2e_real10",
    "e2e_real15",
    "e2e_real20",
    "e2e_real4_noise",
    "e2e_real4_reverb",
    "e2e_holdout8",
]

MODELS = {
    "silero_vad": "/tmp/schnee_poc/model/silero_vad.onnx",
    "titanet_self_export": "/tmp/titanet_export/titanet_self.onnx",
    "titanet_nohead": "/tmp/titanet_export/titanet_nohead.onnx",
    "titanet_nemo": "/tmp/titanet_export/titanet-s.nemo",
    "ort_official_1.24.1_dylib": "/tmp/schnee_poc/ort/onnxruntime-osx-arm64-1.24.1/lib/libonnxruntime.dylib",
    "ort_custom_mac_1.24.1": "/tmp/ort_build/onnxruntime/build/MacOS/Release/libonnxruntime.1.24.1.dylib",
    "ort_android_reduced_integrated": "/tmp/ort_integrated/build/Android/Release/libonnxruntime.so",
    "librispeech_devclean_tarball": "/tmp/librispeech/dev-clean.tar.gz",
}


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def entry(path):
    if not os.path.exists(path):
        return {"path": path, "status": "MISSING"}
    return {
        "path": path,
        "status": "OK",
        "bytes": os.path.getsize(path),
        "sha256": sha256_of(path),
    }


def build_manifest():
    fixtures = {}
    for name in FIXTURES:
        base = f"/tmp/{name}"
        fixtures[name] = {
            "input.f32": entry(os.path.join(base, "input.f32")),
            "ground_truth.json": entry(
                os.path.join(base, "ground_truth.json")
            ),
        }
    return {
        "note": "Digests pin /tmp eval assets; regenerate via "
        "prep_librispeech.py (deterministic for fixed seed+tarball) "
        "and compare. See poc/e2e_real/README.md.",
        "fixtures": fixtures,
        "models": {k: entry(v) for k, v in MODELS.items()},
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument(
        "--committed",
        default=os.path.join(
            os.path.dirname(os.path.abspath(__file__)),
            "fixture-digests.json",
        ),
    )
    args = ap.parse_args()
    manifest = build_manifest()
    if not args.check:
        print(json.dumps(manifest, indent=2))
        return 0
    committed = json.load(open(args.committed))
    problems = []

    def compare_entry(section, name, sub, want, got):
        if not isinstance(want, dict) or not isinstance(got, dict):
            problems.append(f"{section}/{name}/{sub}: malformed entry shape")
            return
        for field in ("sha256", "bytes", "status", "path"):
            if want.get(field) != got.get(field):
                problems.append(
                    f"{section}/{name}/{sub}: {field} mismatch "
                    f"(committed={want.get(field)!r} computed={got.get(field)!r})"
                )

    for section in ("fixtures", "models"):
        want_section = committed.get(section, {})
        got_section = manifest.get(section, {})
        if not isinstance(want_section, dict) or not isinstance(got_section, dict):
            problems.append(f"{section}: malformed section shape")
            continue
        for name, want in want_section.items():
            got = got_section.get(name)
            if got is None:
                problems.append(f"{section}/{name}: missing in computed")
                continue
            if isinstance(want, dict) and "input.f32" in want:
                for k in want:
                    if k not in got:
                        problems.append(f"{section}/{name}/{k}: missing in computed")
                    else:
                        compare_entry(section, name, k, want[k], got[k])
                for k in got:
                    if k not in want:
                        problems.append(
                            f"{section}/{name}/{k}: present in computed but not committed")
            else:
                compare_entry(section, name, "", want, got)
        for name in got_section:
            if name not in want_section:
                problems.append(
                    f"{section}/{name}: present in computed but not committed")

    for p in problems:
        print("MISMATCH:", p)
    print("DIGEST CHECK PASS" if not problems else "DIGEST CHECK FAIL")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
