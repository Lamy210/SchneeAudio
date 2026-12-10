# OpenSpec Change: add-audio-compaction-and-timeline

- ID: add-audio-compaction-and-timeline
- Lane: 5 (Pipeline)
- Status: proposed — Pure Dart parts implemented; ML end-to-end blocked on Lane 4 gate
- Depends on: define-audio-core-contracts (implemented), add-dsp-and-wav (pure Dart parts). ML (Lane 4) is required only for end-to-end VAD/Embedding quality, NOT for the neutral-input pipeline below.
- Affected packages: `packages/schnee_audio_core`

## Summary

Non-destructive compaction, adaptive chunking, TimeMap construction and
restoration, alignment of neutral external segments, and conservative
speaker-ID integration rules — all pure Dart over Core contracts, taking
`VadSegment` as a neutral input. Real VAD/Embedding quality depends on
Lane 4 approval and is out of scope here. Detail:
`docs/design/pipeline-and-timemap.md`, `docs/design/lane-gates.md`.

## Changes

### New Files

| File | Description |
|---|---|
| `packages/schnee_audio_core/lib/src/compaction/compaction.dart` | `compactVadSegments` (OPT-01/02): threshold-based silence deletion, runs, TimeMap entries. |
| `packages/schnee_audio_core/lib/src/compaction/chunking.dart` | `buildChunkPlans`: adaptive splits at silence midpoints with hard-split fallback. |
| `packages/schnee_audio_core/lib/src/timeline/time_map_restore.dart` | Entry-relative restoration (ALIGN-01 core math); delay never re-applied. |
| `packages/schnee_audio_core/lib/src/alignment/alignment.dart` | `alignSegments`, `detectOverlaps` (ALIGN-01/02); text byte-preserved. |
| `packages/schnee_audio_core/lib/src/alignment/speaker_integration.dart` | ML-03 P1 rules: cannot-link, cross-model ban, ambiguous -> UNKNOWN (threshold caller-supplied). |
| `packages/schnee_audio_core/test/lane5_test.dart` | 26 tests incl. 10k-segment scale sanity. |

## Acceptance Criteria Mapping

| Criterion | Evidence |
|---|---|
| OPT-01 low-confidence/short interjections kept conservatively | compaction tests |
| OPT-02 derived audio + TimeMap; deleted audio never claimed restored | compaction/restore tests |
| OPT-03 metrics types exist (production wiring pending) | ProcessingMetrics in Core contract |
| ALIGN-01 gap-crossing segments flagged ambiguous | restore/alignment tests |
| ALIGN-02 overlaps reported, originals preserved, no text edits | alignment tests |
| ML-03 ambiguous speakers stay UNKNOWN; cross-model never merged | speaker integration tests |

## Non-Goals

- Producing real VAD segments/embeddings (Lane 4).
- Sample copying/file writing orchestration (host application / Lane 3+2 wiring).
- Tuned thresholds: VAD threshold, min-keep duration, max silence gap are PoC-calibrated parameters (PIPE-UKN-01..03 = [UNKNOWN]), never hard-coded defaults.

## Verification Commands

```bash
cd packages/schnee_audio_core
dart analyze
dart test
```

Expected result: no issues; all tests pass (118 at time of writing, incl. edge/review-fix/property/segmentation regressions).

## Open Questions

- End-to-end quality (CER/DER impact) NOT_RUN until Lane 4 + evaluation audio exist.
- PIPE-UKN-06 (split vs ambiguous API) resolved as: single AlignedSegment with gapCrossed/isAmbiguous (Core §9.3).
