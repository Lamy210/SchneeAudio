# ADR-003: OSS ハードゲートと例外承認

- **ID:** ADR-003
- **タイトル:** OSS 採用のハードゲート基準と例外承認プロセス
- **Status:** proposed
- **日付:** 2026-12-10
- **決裁者:** 人間・未承認
- **根拠文書:**
  - `docs/technical-proposal-v0.1.md` Section 3.3
  - `docs/investigation/oss-audit-dsp-system.md`
  - `docs/investigation/oss-audit-ai-ml.md`
- `docs/design/core-contracts.md` (v0.2-draft)

## Context

OSS を採用する際、Stars や Forks の数値だけで安全性を判断することはできない。メンテナーの権限分散、ライセンス明確性、セキュリティ対応体制、ビルド再現性が確認されないまま依存すると、供給網攻撃・ライセンス違反・メンテナンス放棄のリスクがある。

提案書 v0.1 Section 3.3 でハードゲート基準が提案されたが、配点・閾値は提案段階であり実測に基づくものではない。

## Decision

### ハードゲート（全項目 PASS が必須）

以下の全てを満たさない OSS は正式採用しない:

1. **商用利用・再配布条件が明確**であること
2. **重大な未対応の既知脆弱性（CVE）** がないこと
3. **ビルド・テストが可能**であること
4. **ライセンス通知と SBOM 作成が可能**であること
5. **Archive 済みでない**こと
6. **メンテナンス継続性が確認できる**こと
7. **リリース・マージ権限を持つ実働者が 2 名以上**と合理的に確認できること（確認できない場合は UNKNOWN として正式採用停止）

### 評価スコア（提案値・人間承認待ち）

| 評価軸 | 配点 | 証跡 |
|---|---:|---|
| 管理体制・継続性 | 30 | MAINTAINERS/CODEOWNERS、マージ者・リリース作成者、集中率 |
| 開発活動・実績 | 15 | 90/365日履歴、リリース履歴、Issue対応 |
| セキュリティ | 15 | OpenSSF Scorecard項目、SECURITY.md、脆弱性対応 |
| テスト・品質 | 15 | CI、Fuzz、実機・数値精度テスト |
| ライセンス・供給網 | 10 | SPDX、モデルカード、SBOM、署名・再現性 |
| 利用規模 | 10 | Stars、Forks、利用実績、pub.dev統計 |
| API・移植性 | 5 | 安定性、Android/iOS ABI、代替可能性 |

- **合格案:** 80 点以上かつ全ハードゲート合格
- **PoC 限定:** 65〜79 点
- **UNKNOWN の項目は加点せず、点数を推測しない**

> **注意:** 上記配点・閾値（80点等）は提案段階の値であり、人間の承認を受けていない。正式な採用判断には人間の決裁が必要。

### 例外承認

長期安定した規格実装や財団管理 OSS で、更新頻度だけでは基準を満たさない場合は、例外 ADR・代替計画・人間承認があれば採用を検討できる。現時点で例外承認済みの OSS は存在しない。

### OS 公式 API と Dart/Flutter 公式 SDK

これらはハードゲートの別枠評価とする。OS 公式 API（AudioRecord, AVAudioEngine）はプラットフォーム依存として必須。

## Consequences

**良い影響:**
- 属人的・小規模な OSS への依存を機械的に排除できる
- 供給網リスクを事前に検出できる
- 採用判断の再現性と監査可能性が確保される

**悪い影響:**
- 技術的に優秀でも管理体制が不明な OSS は採用できない（例: sherpa-onnx G6 FAIL 確定。一次証跡で merged_by 299:1 等を確認）
- 調査コストが増加する
- 閾値設定が不適切だと有用な OSS を過剰に排除する可能性がある

**現在の適用結果:**
- sherpa-onnx: G6 FAIL 確定（一次証跡）→ 正式採用不可（PoC比較対象のみ可）
- miniaudio: Bus Factor 1 → REJECT
- SpeexDSP: ADOPT候補（暫定）。正本GitLab・BSD-3-Clauseは一次確認済みだが、マージ/リリース権限の分散は UNKNOWN（47:1集中・リリース実績1名）、ARM64実ビルドは NOT_RUN のため正式採用の根拠にはできない（`docs/investigation/speex-upstream-2026-12-10.md`）

## Alternatives

1. **Stars/Forks のみで判定:** 人気≠安全性のため不採用
2. **人間判断のみ:** 再現性・監査性が低下するため不採用
3. **OpenSSF Scorecard のみ:** 一部項目のみでは不十分のため補助指標として使用

## 証跡

- `docs/technical-proposal-v0.1.md` Section 3.3: OSS採用ゲート（案）
- `docs/investigation/oss-audit-dsp-system.md`: DSP/システム系 OSS のハードゲート検証結果
- `docs/investigation/oss-audit-ai-ml.md`: AI/ML 系 OSS のハードゲート検証結果
- CHAOSS Contributor Absence Factor: 権限者数ではなく貢献集中度の指標 [S15]
