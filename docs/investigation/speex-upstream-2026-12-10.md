# SpeexDSP 公式上流 一次調査（2026-12-10）

- 方法: GitHub/GitLab API、公式 README/COPYING/CONTRIBUTING の直接取得。ビルドは実施していない（ARM64 実ビルドは NOT_RUN）。
- 既存監査 `oss-audit-dsp-system.md` §2.5 への訂正を含む。

## 結論

| 項目 | 判定 | 要点 |
|---|---|---|
| 公式上流 | **PASS** | 正本は GitLab `gitlab.xiph.org/xiph/speexdsp`（default `main`）。GitHub `xiph/speexdsp` はミラー（リポジトリ説明に明記） |
| ライセンス | **PASS** | `COPYING` 本文を直接確認し **BSD-3-Clause**（GitHub License API は NOASSERTION を返すが本文判定が正） |
| コミット実績（直近12ヶ月） | **PASS（下限6名）** | GitLab/GitHub `main` とも 131コミット、author distinct 下限6名（tmatth 89、Tyler Kim 37、他4名） |
| マージ実績 | **下限2名・集中高** | merged MR 48件中 tmatth 47件、ZXPKNOBB 1件（自己MR）。47:1 に集中 |
| リリース権限 | **UNKNOWN** | 窓内リリース0件。史上唯一のリリース作成者は tmatth のみ（実績下限1名）。メンバー一覧は未認証APIで取得不可（401） |
| CODEOWNERS/MAINTAINERS | **なし（確認済）** | GitLab/GitHub `main` の全281パス中に該当なし |
| Archive | **PASS（非Archive）** | GitHub `archived=false`。GitLab は 2026-12-01 に活動・CI成功 |
| 最終リリース | 特定済 | `SpeexDSP-1.2.1`（2022-06-16 GitLab / 06-17 GitHub、同一リリース）。以降 `main` は post-1.2.1 開発状態 |
| ARM64 静的適合 | **PASS（条件付）** | meson/autotools に NEON probe と `resample_neon.h`（aarch64対応）あり。**CMake には NEON 有効化なし** |
| ARM64 実ビルド（NDK/iOS） | **NOT_RUN** | クロスコンパイル未実施。成功は UNKNOWN |

## 既存監査（oss-audit-dsp-system.md §2.5）への訂正

1. **「実働メンテナー PASS（tmatth, jmvalin）」は誤り。** jmvalin は直近12ヶ月のコミット0件・マージ0件、最後の `main` コミットは 2013-12-06。窓内の第2実績者は ZXPKNOBB（Tyler Kim）。「コミット者≥2」は成立するが根拠人物は誤りであり、権限分散の評価は過大だった。
2. **GitHub ミラーの default branch は旧 `master`（2025-07-05）。** default を clone すると meson/CMake・2026年の NEON 修正を含まない。取得する場合は GitLab `main` の特定コミット（例: `47354aa4…` 2026-12-01）をピン留めすること（バージョン表記はいずれも 1.2.1 で区別できない）。
3. **「NEON/RVV最適化」表記の訂正。** RVV は RISC-V で ARM64 の根拠にならない。NEON はリサンプラ中心の部分最適化で、CMake 経路では無効。
4. **活動の空白の省略を補正。** `main` は 2025-07-05 から約8.5ヶ月の空白を経て 2026-03 に再開。2026-09〜12 の tmatth の活動は確認済みだが連続性は均一ではない。
5. CVE「PASS」は本調査では未確認（**UNKNOWN** に格下げ）。

## 採用ゲートへの影響

- コミット実績・ライセンス・非Archive は一次証跡で PASS。
- ハードゲート「リリース・マージ権限を持つ実働者2名以上と合理的に確認できること」は、実績下限（merge 2名/47:1集中、release 1名）と権限一覧未取得のため **UNKNOWN**。現時点では正式採用の根拠にできない。
- ARM64 実ビルドとアンチエイリアス参照試験（DSP-UKN-01/02/08）は **NOT_RUN** のまま PoC で実施する。

## 証跡（取得日 2026-12-10）

- GitLab プロジェクト/API: https://gitlab.xiph.org/api/v4/projects/22
- COPYING: https://gitlab.xiph.org/xiph/speexdsp/-/raw/main/COPYING
- CONTRIBUTING: https://gitlab.xiph.org/xiph/speexdsp/-/blob/main/CONTRIBUTING.md
- GitHub ミラー注意書き: https://github.com/xiph/speexdsp
- meson/autotools/CMake: https://github.com/xiph/speexdsp/blob/main/meson.build 他 `main` 配下
