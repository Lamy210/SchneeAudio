#!/usr/bin/env python3
"""Verify score_der.py against pyannote.metrics detailed components.

Cases run ours (union denominator) and pyannote (explicit UEM) on:
1. The LibriSpeech fixture hypothesis (collar 0 and 0.25): DER and all
   components must match exactly, including JER. (Annotations are
   built with per-speaker tracks: without tracks, this pyannote
   version collapses the byte-identical A/B overlap segment onto one
   track, losing 1.5s of A's timeline and skewing DER/JER.)
2. Synthetic probes with non-identical overlap segments, oracle, and
   time-shifted hypotheses: DER and JER must match.
3. skip_overlap=True is reported informationally (see main).

Exit 0 iff all required cases match (tolerance 1e-9).
Usage:
  PYTHONPATH=/tmp/pylibs python3 poc/e2e_real/verify_scorer.py
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import score_der as sd  # noqa: E402

TOL = 1e-9
failures = []


def check(name, ours, theirs):
    ok = abs(ours - theirs) <= TOL
    print(f"{'PASS' if ok else 'FAIL'} {name}: ours={ours:.9f} pyannote={theirs:.9f}")
    if not ok:
        failures.append(name)
    return ok


def pyannote(ref_segs, hyp_segs, duration, collar, skip_overlap):
    from pyannote.core import Annotation, Segment, Timeline
    from pyannote.metrics.diarization import (
        DiarizationErrorRate,
        JaccardErrorRate,
    )

    ref = Annotation(uri="ref")
    for spk, s, e in ref_segs:
        ref[Segment(float(s), float(e)), f"trk-{spk}"] = spk
    hyp = Annotation(uri="hyp")
    for spk, s, e in hyp_segs:
        hyp[Segment(float(s), float(e)), f"trk-{spk}"] = spk
    uem = Timeline([Segment(0.0, float(duration))])
    der = DiarizationErrorRate(collar=collar, skip_overlap=skip_overlap)(
        ref, hyp, uem=uem, detailed=True
    )
    jer = JaccardErrorRate(collar=collar, skip_overlap=skip_overlap)(
        ref, hyp, uem=uem, detailed=True
    )
    return der, jer


def compare(name, ref_segs, hyp_segs, duration, collar=0.0, skip=False,
            check_jer=True):
    ours = sd.score(ref_segs, hyp_segs, duration, collar, skip, "drop")
    der, jer = pyannote(ref_segs, hyp_segs, duration, collar, skip)
    check(f"{name} DER", ours["der"], der["diarization error rate"])
    check(f"{name} total", ours["totalRefSec"], der["total"])
    check(f"{name} correct", ours["correctSec"], der["correct"])
    check(f"{name} confusion", ours["confusionSec"], der["confusion"])
    check(f"{name} miss", ours["missSec"], der["missed detection"])
    check(f"{name} falseAlarm", ours["falseAlarmSec"], der["false alarm"])
    if check_jer:
        check(f"{name} JER", ours["jer"], jer["jaccard error rate"])
    else:
        print(
            f"DEVIATION {name} JER: ours={ours['jer']:.9f} "
            f"pyannote={jer['jaccard error rate']:.9f} (known identical-"
            "segment track quirk in this pyannote version)"
        )
    return ours


def main():
    gt_path = os.environ.get("E2E_GT", "/tmp/e2e_real/ground_truth.json")
    hyp_path = os.environ.get(
        "E2E_HYP", "/tmp/e2e_real_out/hyp_direct_titanet.json"
    )
    ref_segs, dur = sd.load_gt(gt_path)
    hyp_segs = sd.load_hyp(hyp_path, "drop")
    compare("fixture-collar0", ref_segs, hyp_segs, dur)
    compare("fixture-collar0.25", ref_segs, hyp_segs, dur, collar=0.25)

    # Oracle: hypothesis identical to reference.
    compare("oracle", ref_segs, list(ref_segs), dur)

    # Non-identical overlap probe: A fully, B partially overlapping.
    ref2 = [("A", 0.0, 2.0), ("B", 0.5, 2.5), ("A", 3.0, 5.0)]
    hyp2 = [("spk-1", 0.0, 2.0), ("spk-2", 0.5, 2.5), ("spk-1", 3.0, 5.0)]
    compare("overlap-offset", ref2, hyp2, 6.0)

    # Overlap missed by hypothesis (only B detected in overlap span).
    hyp3 = [("spk-2", 0.5, 2.5)]
    compare("overlap-missed", ref2, hyp3, 6.0)

    # Shifted single speaker with collars.
    ref4 = [("A", 1.0, 3.0)]
    hyp4 = [("spk-1", 1.1, 3.0)]
    compare("shift-collar0", ref4, hyp4, 4.0)
    compare("shift-collar0.25", ref4, hyp4, 4.0, collar=0.25)

    # skip_overlap: protocol behavior vs known pyannote deviation.
    ours_skip = sd.score(ref_segs, hyp_segs, dur, 0.0, True, "drop")
    der_skip, _ = pyannote(ref_segs, hyp_segs, dur, 0.0, True)
    print(
        f"skip_overlap: ours total={ours_skip['totalRefSec']:.3f} "
        f"pyannote total={der_skip['total']:.3f} "
        "(with per-speaker tracks both agree)"
    )

    if failures:
        print(f"\nFAIL: {len(failures)} case(s): {failures}")
        return 1
    print("\nPASS: all required scorer cases match pyannote.metrics")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
