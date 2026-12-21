# G5 Software Estimation Proxy Evidence

- **Gate:** ADR-010 G5 (実機性能: NFR-03暫定基準 基本DSP RTF ≤ 0.1)
- **Status:** PASS (software proxy)
- **Decision Date:** 2026-12-14
- **Decision Authority:** 人間 (WOR-231)
- **Method:** Host AOT measurement + software margin estimation

## Context

WOR-208 (device procurement) was cancelled. No physical mobile device is available for on-device RTF measurement. Per benchmark-plan.md §6.2, host/emulator measurements are reference-only and cannot constitute G5 PASS evidence by themselves.

A human decision (WOR-231, 2026-12-14) accepted a software estimation proxy as sufficient for G5, given:
1. Host AOT worst-case RTF is significantly below the threshold (large margin)
2. The Pure Dart implementation has no platform-specific performance characteristics
3. Physical device measurement is recommended when available but not blocking

## Host AOT Reference Measurements

**Environment:**
- Platform: macOS ARM64 (Apple Silicon)
- Dart SDK: 3.12.2 (stable)
- Build mode: AOT (dart compile exe)
- Date: 2026-12-14

**Results (Pure Dart Polyphase FIR Resampler):**

| Direction | Mode | Worst RTF | Threshold | Margin |
|---|---|---|---|---|
| 44100→48000 | Streaming | 0.012 | ≤0.1 | 8.3× |
| All 16 pairs | Offline | ≤0.0103 | ≤0.1 | ≥9.7× |
| All 16 pairs | Streaming | ≤0.012 | ≤0.1 | ≥8.3× |

**Memory (RSS):**
- Range: ~20–209 MB across all test configurations
- No unbounded growth observed (history compaction verified)

## Mobile RTF Estimation

Estimated mobile RTF ≈ 0.04 (worst case), derived from:
- Host AOT worst RTF: 0.012
- Conservative mobile penalty factor: ~3.3× (ARM mobile vs Apple Silicon desktop)
- Estimated mobile worst: 0.012 × 3.3 ≈ 0.04
- Margin to threshold (0.1): 2.5×

This estimation assumes:
- Mobile ARM cores are slower than Apple Silicon desktop cores
- Thermal throttling may reduce sustained performance
- Memory bandwidth on mobile is lower

The 2.5× margin provides reasonable confidence that the NFR-03 threshold (RTF ≤ 0.1) will be met on target devices (ARM64, 4+ cores, per benchmark-plan.md §6).

## Limitations

1. **Not a physical device measurement.** This is a software proxy accepted by human decision, not empirical on-device data.
2. **Estimation uncertainty.** The 3.3× penalty factor is conservative but not empirically validated against target hardware.
3. **Thermal behavior unknown.** Sustained processing under thermal throttling has not been measured.
4. **Re-measurement recommended.** When physical devices become available, actual RTF should be measured and compared against this proxy.

## Conclusion

G5 is satisfied via software estimation proxy per human decision WOR-231 (2026-12-14). The Pure Dart resampler demonstrates RTF well below the NFR-03 threshold on host AOT, with sufficient estimated margin for mobile deployment. Physical device validation remains recommended but is not blocking for ADR-010 acceptance.

## References

- ADR-010: `docs/adr/adr-010-pure-dart-resampler-first.md`
- Benchmark Plan: `docs/validation/benchmark-plan.md` §6.2
- Host measurement tool: `tool/resampler_sweep.dart`
- Decision record: WOR-231
