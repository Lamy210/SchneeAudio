# PR #1 マージ条件と分割計画

- 版: 2026-12-10
- 対象: PR #1（ブランチ `docs/technical-proposal-v0.1`、base `main`）
- 原則: **マージは行わない**（本書は条件と計画の定義のみ。人間の承認が前提）

## マージ条件（全て満たすこと）

1. CI がグリーン（`dart.yml` の core/dsp/openspec-check、および必要に応じて native-poc）。
2. 独立レビュー指摘の解消または残存指摘の明示的受諾（記録に残す）。
3. 製品パッケージに未承認PoC依存が混入していないこと（`poc/` は製品依存グラフ外であること。SBOMとpubspecで確認）。
4. ADR-009（接続方式）・ADR-010（リサンプラー正式採用ゲート）の扱いがマージ時点の状態と一致していること（proposed のままマージする場合は、その旨をPR本文に明記し「承認済み」扱いをしない）。
5. 人間のマージ承認。

## PR分割計画（推奨）

現PRは提案書・運用基盤・製品実装・隔離PoCを含むため、マージ前に次の順序で分割することを推奨する:

| 順 | 内容 | 含めるもの | 除外するもの |
|---|---|---|---|
| 1 | 提案書・設計・ADR・OpenSpec・運用基盤 | `docs/`, `openspec/`, `CLAUDE.md`, `.claude/`, `.github/`, `tool/` | — |
| 2 | 製品実装（Core/DSP） | `packages/schnee_audio_core`, `packages/schnee_audio_dsp` | `poc/` |
| 3 | 隔離PoC | `poc/`（別PRまたは別ブランチ維持） | `packages/` への依存追加を伴う変更 |

分割の実行手順（マージ承認時）:

1. ブランチを3系列に再構成する（コミット単位で cherry-pick 可能に整理済み: docs / feat(core) / feat(dsp) / poc / ci / fix 群）。
2. 製品系PRでは `poc/` を含めない。PoCは別PRとして残し、製品マージのブロッカーにしない。
3. 分割後、各PRでCI（dart.yml / native-poc.yml）を再実行し、OpenSpec整合性チェッカーを通す。

## 未承認PoCの混入防止チェック（マージ前確認）

- `packages/*/pubspec.yaml` の dependencies が承認済み範囲のみ（現状: core=Dart SDKのみ、dsp=core pathのみ）。
- `poc/` から `packages/` への依存はあるが逆方向はないこと（製品コードがPoCをimportしていないこと。grepで確認）。
- モデル重み・実音声fixtureがリポジトリに含まれていないこと（`.gitignore` の `models/`、生成fixture除外が有効なこと）。
