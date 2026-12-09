# OpenSpec Change: add-quality-benchmark-and-oss-gates

- ID: add-quality-benchmark-and-oss-gates
- Lane: 6c (Validation / Benchmark / Security)
- Status: proposed — plans defined; follow-up CI/benchmark/dependency-audit implemented (device benchmarks NOT_RUN)
- Depends on: define-audio-core-contracts (Core契約確定後)
- Affected packages: 全パッケージ（横断的検証計画）

## Summary

品質ベンチマーク、セキュリティ検証、およびOSS採用ゲートの受入条件を定義する設計文書群を追加する。本変更は実装コードやCI設定を含むものではなく、PoCおよびP0以降の検証活動の基準となる計画書を定めるものである。

**OSS 監査レポートの位置づけ:**
- OSS 監査レポートの判定は暫定値（一次確認 NOT_RUN）として扱う
- PoC ゲート「全依存ハードゲート合格」の判定対象は、一次証跡取得済みの OSS のみ
- 一次証跡未取得の OSS は P0 開始ゲートの判定対象外

## Changes

### New Files

| File | Description |
|---|---|
| `docs/validation/benchmark-plan.md` | NFR-01〜NFR-11の測定マトリクス、B0〜B5実験系列、RTF/RSS/電力/byte/処理時間の定義式、DER/JER/CER評価条件、話者数層別設計、最低性能端末選定条件、Core契約対応状況(C-01〜C-03はv0.2解決済み、C-04/C-05は未解決)を記載。 |
| `docs/validation/security-validation-plan.md` | 外部通信0件の検証手法（権限無しビルド、ATS、パケットキャプチャ、シンボル検査等）、モデル供給完全性試験、悪意ある入力ファイル耐性、ログ秘匿検証、障害注入・復旧試験、SBOM/LICENSE生成手順、依存allowlist運用案を記載。 |
| `docs/validation/test-strategy-and-fixtures.md` | テスト4層構造(L1〜L4)、合成信号・日本語会議・中断fixture一覧、試験データと閾値調整データの分離手順、TimeMap sample一致検証アルゴリズム、strict realtime違反検出アプローチ比較、契約テスト設計、証跡語彙(PASS/FAIL/BLOCKED/NOT_RUN/UNKNOWN)、PoC合否ゲートのテスト観点再整理を記載。 |

### Acceptance Criteria Mapping

| Criterion | Evidence |
|---|---|
| NFR測定対象・手順・閾値・根拠が明示されている | `benchmark-plan.md` Section 1 の表。全行に「提案」または「UNKNOWN」の根拠ラベル付き |
| B0〜B5の実験系列が変数追加順序で定義されている | `benchmark-plan.md` Section 2。交絡因子統制手順も併記 |
| RTF/RSS/電力/byte/処理時間の定義式と測定境界が明記されている | `benchmark-plan.md` Section 3。Android/iOSの指標差異と[UNKNOWN]項目を記載 |
| DER/JER/CERの評価条件(collar, overlap, 話者数層別, 信頼区間)が定義されている | `benchmark-plan.md` Section 4。条件なき数値目標は無効として扱う旨を明記 |
| 話者数上限超過時の扱いが明示されている | `benchmark-plan.md` Section 5.2。ID統合の限界とUNKNOWN保持の方針 |
| 外部通信0件の検証手法が複数候補で具体化されている | `security-validation-plan.md` Section 1。「コードレビューのみ」は不可とし、6手法を検出能力・限界とともに記載 |
| モデル供給完全性の障害注入試験が定義されている | `security-validation-plan.md` Section 2。未配置/digest不一致/破損/OOMの各シナリオと録音継続確認手順 |
| 悪意ある入力ファイルへの耐性試験が定義されている | `security-validation-plan.md` Section 3。WAVヘッダ偽装、オーバーフロー、切り詰め等のケース |
| ログ秘匿の検証方法が定義されている | `security-validation-plan.md` Section 4。原音・Embedding・文字起こしが既定ログに含まれないことの確認手順 |
| テスト階層(L1〜L4)と実行前提が定義されている | `test-strategy-and-fixtures.md` Section 1。scaffold前は実行不可であることを明記 |
| fixture一覧と調達計画が記載されている | `test-strategy-and-fixtures.md` Section 2。実データは許諾済みのみ。未確保分は[UNKNOWN] |
| 試験データと閾値調整データの分離手順が定義されている | `test-strategy-and-fixtures.md` Section 3。過学習防止のための分割・再利用禁止ルール |
| TimeMap検証のリサンプル経路手順が明記されている | `test-strategy-and-fixtures.md` Section 4.2。C-01はv0.2-draftで解決済み、検証手順を記載 |
| strict realtime違反検出の候補手法が比較されている | `test-strategy-and-fixtures.md` Section 5。custom_lint/analyzer plugin/実行時assert/レビュー/Native検証の5手法 |
| 証跡語彙がPASS/FAIL/BLOCKED/NOT_RUN/UNKNOWNに限定されている | `test-strategy-and-fixtures.md` Section 7。未実行をPASSとしない |
| PoC合否ゲートがテスト観点で再整理されている | `test-strategy-and-fixtures.md` Section 8 |
| Core契約の未解決事項(C-04/C-05)が要求として記録されている | `benchmark-plan.md` Section 7 および `test-strategy-and-fixtures.md` Section 9。C-01/C-02/C-03はv0.2-draftで解決済み |

## Follow-up implementation (2026-12-10)

当初の Non-Goals（コード・CI を含まない）は計画変更として上書きする。以下を追加済み:

| 追加物 | 内容 |
|---|---|
| `.github/workflows/dart.yml` | 純 Dart 2パッケージの format/analyze/test CI（ubuntu。macOSランナーは費用承認待ち） |
| `packages/schnee_audio_dsp/tool/benchmark.dart` | ホストJITマイクロベンチ（JSON出力）。実機RTFの証跡ではないことを出力に明記 |
| `docs/investigation/dependency-audit-2026-12-10.md` | pubspec/lock と LICENSE の確認結果。ネットワークAPI 0件を確認 |

実機ベンチマーク・CVEスキャン・参照実装との数値比較（リサンプラー等）は引き続き **NOT_RUN**。

## Non-Goals

- 実装コード（テストコード、ベンチマークharness、CIファイル）の作成 ※フォローアップで解消（上記参照）
- 実機ビルドの実行
- OSS採否の最終判断（oss-auditorおよび人間の承認事項）
- Core契約の変更: C-01/C-02/C-03 は v0.2-draft で解決済み。C-04/C-05 は引き続き未解決（要求として記録）
- 未承認OSS依存の追加
- 実機なしの性能値・精度・削減率の断定

## Verification Commands

本変更は設計文書の追加のみであり、実行可能な検証コマンドは存在しない。
以下は文書の整合性確認手順:

```bash
# ファイル存在確認
ls -la docs/validation/benchmark-plan.md
ls -la docs/validation/security-validation-plan.md
ls -la docs/validation/test-strategy-and-fixtures.md

# Core契約への参照整合性（grepによる簡易チェック）
grep -c 'core-contracts.md' docs/validation/*.md
grep -c 'contracts.dart' docs/validation/*.md

# [UNKNOWN] マーカーの数（推測で補完していないことの証跡）
grep -c '\[UNKNOWN\]' docs/validation/*.md
```

Expected result: 全ファイルが存在し、Core契約への参照が含まれ、[UNKNOWN]が適切に配置されていること。

## Impact on Public API

なし。本変更は設計文書の追加のみであり、公開APIに影響を与えない。

## Cross-Lane Dependencies

- Lane 1 (Core): C-04/C-05の未解決事項について、解決時に本計画の該当箇所を更新する（C-01/C-02/C-03はv0.2-draftで解決済み、benchmark-plan.md Section 7 に反映済み）
- Lane 2 (DSP): DSP-02のWAV耐性試験、リサンプル精度検証のfixture要件
- Lane 3 (Mobile): NFR-01録音連続性、IO-01/02の障害注入試験、実機テスト基盤
- Lane 4 (ML): ML-01モデル供給完全性試験、VAD/EmbeddingのRTF測定
- Lane 5 (Pipeline): TimeMap検証アルゴリズム、compaction品質評価
- Lane 6a/6b (OSS Auditor): ハードゲート判定結果の反映、SBOM/LICENCE通知生成

## Open Questions

- C-04/C-05はCore契約側の未解決事項として記録済み。Lane 1での解決待ち。C-01/C-02/C-03はv0.2-draftで解決済み
- T-01〜T-07はテスト戦略側の未確定事項。PoC開始までに順次解消する
- NFR-04(UI応答性)の具体的閾値は[UNKNOWN]。Baseline比較後に確定する
- NFR-09(発熱・電力)の閾値は[UNKNOWN]。PoC実測後に確定する
