# poc/rnnoise_poc — RNNoise isolated verification (not a dependency)

Reproduction notes for the 2026-12-10 isolated PoC. Results and the
adoption gate discussion live in
`docs/investigation/p1p2-technology-2026-12-10.md`. Nothing here is
shipped; RNNoise source/models are never committed.

## Reproduction (macOS arm64 reference)

1. Clone the canonical repo at tag v0.2:
   `git clone --depth 1 --branch v0.2 https://gitlab.xiph.org/xiph/rnnoise`
2. `./autogen.sh && ./configure && make` FAILS on arm64 as-is
   (`vec_neon.h` references a missing `os_support.h` in v0.2).
   The verified workaround applies the two upstream-main fixes
   for those files to the local copy only (see the investigation
   doc). No meson.build exists in v0.2/main.
3. `./autogen.sh` downloads the model weights
   (`download_model.sh`, ~22MB, no checksum verification in v0.2 —
   record the downloaded file's SHA-256 in your own notes).
4. Run the demo at 48 kHz mono s16le:
   `rnnoise_demo < in.raw > out.raw`
   Expect 480 samples (10ms) dropped at the head by the demo and a
   +20ms (960@48k) intrinsic delay in the output; compensate both
   before downstream timing use (TimeMap must record the delay).
5. Resample 16k->48k->16k around the demo for the 16k fixtures
   (the PoC used a 193-tap Kaiser FIR; round-trip correlation
   0.9998 was verified separately).

## Gate blockers recorded by the PoC

- Model weights have no separate LICENSE file (applicability
  UNKNOWN); v0.2 download has no checksum.
- No official Android/iOS build procedure exists in-tree.
- Quiet speech can be strongly suppressed (downstream VAD/
  embedding impact NOT_RUN).
