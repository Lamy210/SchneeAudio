#!/usr/bin/env python3
"""DER/JER scorer for spliced-speech E2E hypotheses (harness-local).

Denominator convention (default `multiplicity`): total = sum(duration x
n_reference_speakers) over scored regions (overlap counted per
speaker). Matches pyannote.metrics with per-speaker-track
annotations (see verify_scorer.py). `union` mode is an UNVERIFIED
sensitivity variant (not cross-checked against pyannote).
Implements the protocol defined in
docs/investigation/speaker-embedding-2026-12-10.md (sec. 4):
- UEM declared explicitly (here: full file unless --uem given)
- collar = TOTAL width extruded +-collar/2 around reference
  boundaries (pyannote.metrics semantics)
- skip_overlap removes multi-speaker reference regions
- Hungarian optimal speaker mapping (scipy linear_sum_assignment)
  computed on the extruded (scored) region
- JER per pyannote.metrics JaccardErrorRate definition
- Reference segments of one speaker must be non-overlapping
  (harness GT satisfies this); same-speaker self-overlap is out of
  scope and unverified against pyannote (set-based atoms).
- UNKNOWN handling modes: drop (primary), unique-id (sensitivity),
  single-label (forbidden as primary; reported only if requested)

Cross-checks against pyannote.metrics when importable
(PYTHONPATH=/tmp/pylibs) and reports any disagreement.

Usage:
  python3 poc/e2e_real/score_der.py \
      --gt /tmp/e2e_real/ground_truth.json \
      --hyp /tmp/e2e_real_out/hyp_direct_titanet.json \
      [--collar 0.25] [--skip-overlap] [--unknown-mode drop|unique|single]
      [--denominator union|multiplicity]
"""

import argparse
import json
import math
from collections import defaultdict

import numpy as np
from scipy.optimize import linear_sum_assignment


def load_gt(path):
    with open(path) as f:
        doc = json.load(f)
    segs = [
        (s["speaker"], float(s["startSec"]), float(s["endSec"]))
        for s in doc["segments"]
    ]
    return segs, float(doc.get("durationSec", 0) or max(e for _, _, e in segs))


def load_hyp(path, unknown_mode):
    with open(path) as f:
        doc = json.load(f)
    segs = []
    for i, s in enumerate(doc["hypothesis"]):
        spk = s["speaker"]
        if spk == "UNKNOWN":
            if unknown_mode == "drop":
                continue
            if unknown_mode == "unique":
                spk = f"UNKNOWN_{i}"
            # single: keep literal UNKNOWN label
        segs.append((spk, float(s["startSec"]), float(s["endSec"])))
    return segs


def extrude(uem, ref_segs, collar, skip_overlap):
    """Return scored intervals: UEM minus collar zones minus overlaps."""
    scored = list(uem)
    if collar > 0:
        zones = []
        for _spk, s, e in ref_segs:
            zones.append((s - collar / 2, s + collar / 2))
            zones.append((e - collar / 2, e + collar / 2))
        scored = subtract(scored, zones)
    if skip_overlap:
        # Regions where >=2 DISTINCT ref speakers are simultaneously
        # active (same-speaker self-overlap does not count).
        bounds = sorted({t for _spk, s, e in ref_segs for t in (s, e)})
        zones = []
        for a, b in zip(bounds, bounds[1:]):
            if b <= a:
                continue
            mid = (a + b) / 2
            distinct = {spk for spk, s, e in ref_segs if s <= mid < e}
            if len(distinct) >= 2:
                zones.append((a, b))
        scored = subtract(scored, zones)
    return scored


def subtract(intervals, zones):
    out = []
    for s, e in intervals:
        pieces = [(s, e)]
        for zs, ze in zones:
            nxt = []
            for ps, pe in pieces:
                if ze <= ps or zs >= pe:
                    nxt.append((ps, pe))
                    continue
                if ps < zs:
                    nxt.append((ps, zs))
                if ze < pe:
                    nxt.append((ze, pe))
            pieces = nxt
        out.extend(pieces)
    return [(s, e) for s, e in out if e > s]


def atomic_intervals(scored, ref_segs, hyp_segs):
    bounds = set()
    for s, e in scored:
        bounds.add(s)
        bounds.add(e)
    for _spk, s, e in ref_segs + hyp_segs:
        bounds.add(s)
        bounds.add(e)
    pts = sorted(bounds)
    atoms = []
    for a, b in zip(pts, pts[1:]):
        if b <= a:
            continue
        mid = (a + b) / 2
        if not any(s <= mid < e for s, e in scored):
            continue
        ref = {spk for spk, s, e in ref_segs if s <= mid < e}
        hyp = {spk for spk, s, e in hyp_segs if s <= mid < e}
        atoms.append((a, b, ref, hyp))
    return atoms


def score(ref_segs, hyp_segs, duration, collar, skip_overlap, unknown_mode,
          denominator="multiplicity"):
    uem = [(0.0, duration)]
    scored = extrude(uem, ref_segs, collar, skip_overlap)
    atoms = atomic_intervals(scored, ref_segs, hyp_segs)

    ref_speakers = sorted({s for s, _, _ in ref_segs})
    hyp_speakers = sorted({s for s, _, _ in hyp_segs})
    # Co-occurrence matrix on the scored region.
    cooc = defaultdict(float)
    for a, b, ref, hyp in atoms:
        for r in ref:
            for h in hyp:
                cooc[(r, h)] += b - a
    mapping = {}
    if ref_speakers and hyp_speakers:
        mat = np.zeros((len(ref_speakers), len(hyp_speakers)))
        for (r, h), v in cooc.items():
            mat[ref_speakers.index(r), hyp_speakers.index(h)] = v
        rows, cols = linear_sum_assignment(-mat)
        for ri, ci in zip(rows, cols):
            if mat[ri, ci] > 0:
                mapping[hyp_speakers[ci]] = ref_speakers[ri]

    total = correct = confusion = miss = fa = 0.0
    for a, b, ref, hyp_raw in atoms:
        d = b - a
        # Mirror pyannote-metrics LabelMatcher: pair ref/hyp labels
        # one-to-one (Hungarian on the match matrix after global
        # mapping); unpaired hyp = false alarm, unpaired ref = miss,
        # paired-but-unmatched = confusion. Unmapped hyp speakers
        # keep their own label (never match a ref label).
        hyp = [mapping.get(h, h) for h in hyp_raw]
        ref_list = sorted(ref)
        nr, nh = len(ref_list), len(hyp)
        n_pairs = min(nr, nh)
        matches = 0
        if n_pairs > 0:
            mm = np.zeros((nr, nh), dtype=bool)
            for ri, r in enumerate(ref_list):
                for hi, h in enumerate(hyp):
                    mm[ri, hi] = r == h
            rows, cols = linear_sum_assignment(~mm)
            matches = int(mm[rows, cols].sum())
        if denominator == "union":
            # UNVERIFIED sensitivity variant: total counts overlap
            # once. Not pyannote-matching (see header); do not use
            # as the primary condition.
            total += d if nr > 0 else 0.0
            miss += d * (max(0, 1 - min(nr, nh)) if nr > 0 else 0)
        else:  # multiplicity (NIST-style)
            total += d * nr
            miss += d * max(0, nr - nh)
        correct += d * matches
        confusion += d * (n_pairs - matches)
        fa += d * max(0, nh - nr)
    der = (confusion + miss + fa) / total if total > 0 else 0.0

    # JER per pyannote.metrics JaccardErrorRate: per reference
    # speaker, union/fa/miss against its single mapped hypothesis
    # speaker (unmapped reference speaker -> JER 1.0), averaged over
    # reference speakers. Computed on the scored (extruded) region.
    jer_values = []
    inv_mapping = {}
    for h, r in mapping.items():
        inv_mapping.setdefault(r, h)
    # pyannote averages over reference speakers present in the scored
    # region (labels after uemify cropping); speakers whose segments
    # all fall outside the scored region are excluded.
    scored_speakers = sorted(
        {r for _a, _b, ref, _hyp in atoms for r in ref}
    )
    for r in scored_speakers:
        h_label = inv_mapping.get(r)
        if h_label is None:
            jer_values.append(1.0)
            continue
        total_r = fa_r = miss_r = 0.0
        for a, b, ref, hyp_raw in atoms:
            d = b - a
            has_ref = r in ref
            has_hyp = h_label in hyp_raw
            if has_ref or has_hyp:
                total_r += d
            if has_hyp and not has_ref:
                fa_r += d
            if has_ref and not has_hyp:
                miss_r += d
        jer_values.append((fa_r + miss_r) / total_r if total_r > 0 else 1.0)
    jer = sum(jer_values) / len(jer_values) if jer_values else 0.0
    return {
        "der": der,
        "jer": jer,
        "totalRefSec": total,
        "correctSec": correct,
        "confusionSec": confusion,
        "missSec": miss,
        "falseAlarmSec": fa,
        "mapping": mapping,
        "unknownMode": unknown_mode,
        "collar": collar,
        "skipOverlap": skip_overlap,
        "denominator": denominator,
    }


def pyannote_crosscheck(ref_segs, hyp_segs, duration, collar, skip_overlap):
    try:
        from pyannote.core import Annotation, Segment, Timeline
        from pyannote.metrics.diarization import (
            DiarizationErrorRate,
            JaccardErrorRate,
        )

        # Per-speaker tracks: without them, pyannote collapses
        # byte-identical segments of different speakers onto one
        # track (losing one label's timeline). Tracks keep every
        # speaker's segments distinct, matching the GT semantics.
        ref = Annotation(uri="ref")
        for spk, s, e in ref_segs:
            ref[Segment(float(s), float(e)), f"trk-{spk}"] = spk
        hyp = Annotation(uri="hyp")
        for spk, s, e in hyp_segs:
            hyp[Segment(float(s), float(e)), f"trk-{spk}"] = spk
        uem = Timeline([Segment(0.0, float(duration))])
        der_metric = DiarizationErrorRate(
            collar=collar, skip_overlap=skip_overlap
        )
        der_detail = der_metric(ref, hyp, uem=uem, detailed=True)
        jer_metric = JaccardErrorRate(
            collar=collar, skip_overlap=skip_overlap
        )
        jer_detail = jer_metric(ref, hyp, uem=uem, detailed=True)
        return {
            "der": float(der_detail["diarization error rate"]),
            "derComponents": {
                "total": float(der_detail["total"]),
                "correct": float(der_detail["correct"]),
                "confusion": float(der_detail["confusion"]),
                "miss": float(der_detail["missed detection"]),
                "falseAlarm": float(der_detail["false alarm"]),
            },
            "jer": float(jer_detail["jaccard error rate"]),
        }
    except Exception as exc:  # noqa: BLE001
        return f"UNAVAILABLE: {exc}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gt", required=True)
    ap.add_argument("--hyp", required=True)
    ap.add_argument("--collar", type=float, default=0.0)
    ap.add_argument("--skip-overlap", action="store_true")
    ap.add_argument(
        "--unknown-mode", choices=["drop", "unique", "single"], default="drop"
    )
    ap.add_argument(
        "--denominator", choices=["union", "multiplicity"], default="multiplicity"
    )
    ap.add_argument("--crosscheck", action="store_true")
    args = ap.parse_args()

    ref_segs, duration = load_gt(args.gt)
    hyp_segs = load_hyp(args.hyp, args.unknown_mode)
    result = score(
        ref_segs, hyp_segs, duration, args.collar, args.skip_overlap,
        args.unknown_mode, denominator=args.denominator,
    )
    if args.crosscheck:
        result["pyannoteDer"] = pyannote_crosscheck(
            ref_segs, hyp_segs, duration, args.collar, args.skip_overlap
        )
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
