# SchneeAudio OpenSpec Change Index

## Status Legend

- **proposed**: ドラフト段階、レビュー待ち
- **accepted**: レビュー通過、実装着手可
- **pending / BLOCKED**: 前提条件未達（依存する変更や契約・承認待ち）。ゲートの詳細は `docs/design/lane-gates.md`
- **implemented（部分）**: Pure Dart 部分のみ実装済みで、残部がゲート待ちであることを明記した状態

## Changes

| ID | Title | Status | Lane | Depends On | File |
|---|---|---|---|---|---|
| define-audio-core-contracts | Core データ契約・型・バッファ | accepted — implemented | 1 | - | openspec/changes/define-audio-core-contracts.md |
| add-dsp-and-wav | DSP・PCM変換・WAV入出力 | proposed — Pure Dart implemented (incl. streaming resampler); ADR-010 device gate NOT_RUN | 2 | core-contracts | openspec/changes/add-dsp-and-wav.md |
| add-mobile-capture | Android/iOS 録音・セッション・復旧 | proposed — BLOCKED (ADR-009 approval) | 3 | core-contracts, ADR-009 | openspec/changes/add-mobile-capture.md |
| add-local-vad-and-embedding | ローカル VAD・Embedding・モデル管理 | proposed — BLOCKED (OSS/model gates per candidate) | 4 | core-contracts, oss-gates | openspec/changes/add-local-vad-and-embedding.md |
| add-audio-compaction-and-timeline | Compaction・TimeMap・Alignment | proposed — Pure Dart implemented; ML end-to-end BLOCKED on Lane 4 gate | 5 | core-contracts, dsp (pure parts); ml only for end-to-end | openspec/changes/add-audio-compaction-and-timeline.md |
| add-quality-benchmark-and-oss-gates | ベンチマーク・セキュリティ検証計画 | proposed — plans + CI/benchmark/audit implemented; device NOT_RUN | 6c | core-contracts, oss-audit | openspec/changes/add-quality-benchmark-and-oss-gates.md |

## Cross-Cutting Concerns

- **ゲート方式:** 「P0 全体一律 NO-GO」からレーン別ゲートへ読み替え済み（根拠: `docs/design/lane-gates.md`、提案書 v0.2 §10 追補）。ML 依存未達は ML を含む辺のみを止め、Core/DSP(Pure)/Pipeline(Pure)/Quality の進行を妨げない。
- **ADR-005 (データ契約):** proposed（v0.2-draft rev.3 を反映。Lane 1 実装がこれに追随）
- **ADR-009 (FFI 直接使用):** proposed — 人間承認待ち。本変更票群は承認を前提とせず、接続方式が決まるまでの先行範囲を `lane-gates.md` に定義
- **sherpa-onnx:** G6 FAIL（一次証跡確定）を維持。正式採用しない。例外承認なし

## Related Documents

- ADR: `docs/adr/adr-001` `docs/adr/adr-002` `docs/adr/adr-003` `docs/adr/adr-004` `docs/adr/adr-005` `docs/adr/adr-006` `docs/adr/adr-007` `docs/adr/adr-008` `docs/adr/adr-009` `docs/adr/adr-010`
- Core Contracts: `docs/design/core-contracts.md` (v0.2-draft)
- Lane Gates: `docs/design/lane-gates.md`
- Lane 3 Contracts/PoC: `docs/design/lane3-contracts-and-poc.md`
- ML Verification: `docs/investigation/ort-silero-verification-2026-12-10.md`, `docs/investigation/speaker-embedding-2026-12-10.md`, `docs/investigation/resampler-comparison-2026-12-10.md`, `docs/investigation/cve-audit-2026-12-10.md`
- OSS Audit: `docs/investigation/oss-audit-dsp-system.md`, `docs/investigation/oss-audit-ai-ml.md`, `docs/investigation/speex-upstream-2026-12-10.md`, `docs/investigation/dependency-audit-2026-12-10.md`
- Validation Plans: `docs/validation/benchmark-plan.md`, `docs/validation/security-validation-plan.md`, `docs/validation/test-strategy-and-fixtures.md`
