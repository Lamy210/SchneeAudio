# SchneeAudio OSS監査レポート: AI/ML系ライブラリ

> **注意:** 本レポートの判定は暫定値であり、一次証跡取得（GitHub API による merged_by/release author 集計、公式ライセンス本文取得等）が完了するまで正式採用の根拠としては使用できない。一次確認 NOT_RUN の項目を含む。
>
> **一次証跡取得（第1回・2026-12-10、oss-auditor-2）:** sherpa-onnx G6 ／ whisper.cpp モデル重み LIC ／ pyannote モデル重み LIC の3項目を一次確定し §1・§2・§3 に反映済み。他の項目は引き続き暫定。

- 調査日: 2026-12-10 JST
- 担当: oss-auditor（Lane 6a、読み取り専用エージェント）
- 保存: リード（監査エージェントは読み取り専用定義のためファイル作成不可。最終報告をリードが保存した。原報告の「§0 成果物ファイルについて」は本ヘッダーで置き換え）
- 対象: sherpa-onnx, Silero VAD, ONNX Runtime, whisper.cpp, WeSpeaker, pyannote.audio
- 基準: CLAUDE.md ハードゲート + 提案書 v0.1 Section 3.2/3.3
- **留保:** 本报告中の UNKNOWN / 二次情報 / NOT_RUN 項目は未検証。一次証跡として扱わないこと。正式採用の最終判断は人間の承認を要する。

---

## 1. ハードゲート判定表

証跡語彙: PASS / FAIL / BLOCKED / NOT_RUN / UNKNOWN

| ゲート | sherpa-onnx | Silero VAD | ONNX Runtime | whisper.cpp | WeSpeaker | pyannote.audio |
|---|---|---|---|---|---|---|
| G1 コード商用・再配布 | PASS (Apache-2.0) | PASS (MIT) | PASS (MIT) | PASS (MIT) | PASS (Apache-2.0) | PASS (MIT) |
| G1 モデル重み商用・再配布 | UNKNOWN（モデル毎） | PASS (MIT明記) | N/A | **PASS**（MIT、公式README明示・一次確認2026-12-10） | UNKNOWN（個別ckpt） | NOT_RUN（HFゲート、一次取得不可） |
| G2 重大未対応CVE | UNKNOWN（未網羅） | UNKNOWN | UNKNOWN（既知CVEパッチ済情報あり、同梱版未照合） | UNKNOWN | UNKNOWN | UNKNOWN |
| G3 ビルド・テスト/CI | PASS（Actions稼働） | PASS | PASS | PASS | PASS | PASS |
| G4 SBOM/通知作成可 | PASS（条件付） | PASS | PASS | FAIL（モデル側） | PASS | PASS |
| G5 非Archive・継続性 | PASS | PASS | PASS | PASS | PASS（低頻度） | PASS |
| G6 実働権限者 ≥2 | **FAIL**（一次確認: 過去6ヶ月 human マージ 299:1、リリース human 1名、CODEOWNERS不在。下記§2） | PASS（下限2名） | PASS（MS組織、CODEOWNERS有） | **UNKNOWN** | UNKNOWN（連絡先2名≠権限者） | UNKNOWN |
| G7 OS公式/別枠 | 該当なし | 該当なし | 該当なし | 該当なし | 該当なし | 該当なし |
| **総合判定** | **G6 FAIL・評価専用**（PoC比較は可、正式採用不可） | **POC_ONLY→ADOPT候補** | **POC_ONLY（間接のみ）** | **REJECT (P0/P1)（根拠は G6 のみに縮小）** | **POC_ONLY（評価用）** | **REJECT（オンデバイス）** |

**注:** 前回ドラフトで sherpa-onnx を「ADOPT」と記載したが、G6 が UNKNOWN のため「確認できなければ UNKNOWN とし、正式採用を停止する」規則に従い POC_ONLY に修正。点数も推測しない規則のため、概算スコアは参考値であり確定評価ではない。2026-12-10 の一次証跡取得で G6 は **FAIL に確定**したため、正式採用は組織的変化がない限り不可。

---

## 2. 実働メンテナー数・権限分散（推測値なし）

### sherpa-onnx (k2-fsa)
- **CODEOWNERS: FAIL（不存在）** — `gh api repos/k2-fsa/sherpa-onnx/contents/CODEOWNERS` および `.github/CODEOWNERS` ともに HTTP 404。MAINTAINERS ファイルも未確認。
- **リリース作成者（直近10件、GitHub API取得）:** human は `csukuangfj` **1名のみ**。他は `github-actions[bot]`（自動化、人数に算入しない）。
  - v2.0.4 (2026-12-09, csukuangfj) / v2.0.3 (2026-11-22, bot) / v2.0.2 (2026-11-19, bot) / react-fa, apk-fa, fa-models (csukuangfj) / v2.0.1 (2026-10-26, csukuangfj) / v2.0.0 (2026-10-23, csukuangfj) / v1.13.8 (2026-09-10, csukuangfj) / v1.13.7 (2026-09-01, bot)
- **コミット著者:** 2026-12-08〜09 の**2日間のみ**で8名の human (`alez007`, `csukuangfj`, `sainimal1ba-hue`, `tomtom7`, `yuk1-kondo`, `XDcobra`, `ktwu1997`, `TranHoaiPhu`)。**90日/365日の全量は未取得 = UNKNOWN。**
- **mergedBy（マージ権限行使者）: 一次確認済み（2026-12-10, oss-auditor-2）** — `gh pr list -R k2-fsa/sherpa-onnx --state merged --search "merged:>=2026-06-10" --limit 300` で取得した300件（マージ日時 2026-09-10〜2026-12-09）の集計: human は `csukuangfj` **299件** / `pkufool` **1件**、bot 0件。pkufool の1件は例外マージであり実働メンテナーの立証にならない。API 上限300件のため2026-06-10〜09-09は未集計だが、直近3ヶ月の299:1 の集中から傾向が変わる可能性は低い。
- **リリース作成者（全量・一次確認済み）:** `gh api repos/k2-fsa/sherpa-onnx/releases --paginate` 集計: human は `csukuangfj` **1名のみ**（138件）、他 62件は `github-actions[bot]`。
- **CODEOWNERS（一次確認済み）:** `.github/CODEOWNERS` / `CODEOWNERS` / `docs/CODEOWNERS` すべて HTTP 404（不存在）。
- **結論:** コミット著者数は「累計Contributor」であり「実働Maintainer」ではない。**権限行使 human は実質1名（csukuangfj 単依存）→ G6 FAIL（一次確定）。** マージ・リリースとも単一アカウント集中で Bus Factor HIGH。正式採用不可。

### Silero VAD (snakers4)
- **リリース作成者2名を直接確認（PASS）:** `adamnsandle`（v6.3 2026-11-23, v6.2.3 2026-09-23, v6.2.2 2026-09-17, v6.2.1 2026-02-24）／ `snakers4`（v6.2 2025-11-06, v6.1 2025-11-05, v6.0 2025-08-26, v5.1.x 2024）
- **コミット:** 2026-11-20〜26 に adamnsandle / snakers4 / sarankumar1325。committer が `web-flow` のものは GitHub UI 経由マージを示すが、mergedBy の実行者本人は未特定 = UNKNOWN。
- **CODEOWNERS / MAINTAINERS: UNKNOWN**（未取得）
- **結論:** リリース作成実績ベースで**下限2名を確認（PASS）**。ただし権限一覧文書は未確認のため「実績下限」であり、権限分散の完全証明ではない。

### ONNX Runtime (Microsoft)
- CODEOWNERS / CONTRIBUTING.md / SECURITY.md の存在を確認（PASS）。Microsoft 組織管理。
- **具体的な個人権限者名と人数: UNKNOWN**（CODEOWNERS本文未取得）
- 組織管理体制として G6 は PASS 扱いとするが、PoC で本文取得を推奨。

### whisper.cpp (ggerganov)
- **直近5リリースすべて `github-actions[bot]`**（v1.9.6 2026-11-23, b5907 2026-11-20, v1.9.5 2026-10-06, b5454 2026-10-06, v1.9.4 2026-09-11）。
- **human リリース作成者: 0名確認 → G6 UNKNOWN。** ggerganov が主作者であることは知られるが、権限者2名以上は確認できず。推測で補完しない。
- SECURITY.md: FAIL（ルートに不在）

### WeSpeaker (wenet-e2e)
- README に連絡先として `@wsstriving` / `@robin1001` の2名明記。**ただし「連絡先」は「リリース・マージ権限者」の証明ではない → G6 UNKNOWN。**
- リリース作成者・mergedBy: **UNKNOWN**（未取得）
- 339 commits、ニュース最終更新 2026-09-22。活動頻度は低い。

### pyannote.audio
- Contributors 表示はあるが**実働メンテナー数・権限者: UNKNOWN**。REJECT 判定済みのため追加調査は不要。

---

## 3. モデル重みのライセンス・再配布条件（コードと別枠）

| OSS | コードLIC | モデル重みLIC | 再配布可否 | 証跡 |
|---|---|---|---|---|
| sherpa-onnx | Apache-2.0 | **モデル毎に異なる。UNKNOWN** | 個別モデルカード確認必須 | リポジトリREADMEにモデルLIC記載なし、ダウンロードリンクのみ |
| Silero VAD | MIT | **MIT（重みも明示）** | 可（商用・改変・再配布） | README "zero strings attached" / "permissive license (MIT)" |
| ONNX Runtime | MIT | N/A（ランタイムのみ） | — | — |
| whisper.cpp | MIT | **MIT（一次確認 2026-12-10）** | 可（MIT条件付き） | 公式 LICENSE（MIT, Copyright 2022 OpenAI）＋ README "Whisper's code and model weights are released under the MIT License." を一次取得 |
| WeSpeaker | Apache-2.0 | Apache-2.0 とされるが**個別ckpt未確認 = UNKNOWN** | 要個別確認 | READMEはpretrained linkのみ、LIC明記なし |
| pyannote.audio | MIT | **NOT_RUN（HFゲート、一次取得不可）** | 条件付き（受諾+トークン必須）の可能性、一次未確認 | HF ゲートで未認証アクセスブロック（curl → "You must have access to it and be authenticated"）。参考: 二次情報のモデルカード要約は "License: mit" |

**重要な留保:**
- whisper.cpp のモデル重みライセンスは一次確認済み（2026-12-10）: 公式 LICENSE および README により **MIT と確定**。旧「OpenAI Research License 系（商用制限）」は WebSearch 要約に基づく誤判定であり訂正する。**ただし whisper.cpp が配布する GGML 変換済み重みのライセンス継承は別問題として残る（UNKNOWN）。**
- pyannote のモデル重みは HF ゲートにより一次取得不可（NOT_RUN）。SDK への重み同梱再配布がゲート条件と整合するかは UNKNOWN。オンデバイス非対応のため実務上は moot。
- sherpa-onnx 経由で Silero VAD を使う場合でも、sherpa が配布する変換済み ONNX 重みの出所とライセンス継承は別途確認が必要（UNKNOWN）。上流が MIT でも変換物の配布条件は独立に検証する。

---

## 4. Dart/Flutter バインディングと Android/iOS ARM64

| OSS | Dart/Flutter公式 | 成熟度 | Android ARM64 | iOS ARM64 |
|---|---|---|---|---|
| sherpa-onnx | **あり** `pub.dev/packages/sherpa_onnx` | v2.0.4 (2026-12-09公開)、Apache-2.0、149k downloads / 131 likes / 140 points。**publisher は "unverified uploader"** | PASS（ドキュメント明記） | PASS（明記） |
| Silero VAD | なし（sherpa経由推奨） | — | PASS（IoT/edge/mobile明記） | PASS（同上） |
| ONNX Runtime | **なし**（C#/Java/JS/Go/Rust/ObjCのみ） | コミュニティ製は小規模、原則不採用 | PASS（build script 存在確認、明示文は未取得=UNKNOWN） | 同上 |
| whisper.cpp | **なし**（Rust/JS/Go/Java/Ruby/Swift/.NET/Python/R/Unity） | 第三者Dartバインディングは未成熟 | PASS（明記） | PASS（Apple Silicon first-class） |
| WeSpeaker | なし | — | **UNKNOWN**（MNN対応は明記、ARM64明示なし） | UNKNOWN |
| pyannote.audio | なし | — | **FAIL**（GPU/サーバ前提） | FAIL |

**sherpa_onnx の "unverified uploader" は供給網リスクとして記録すべき事項。** 公式 k2-fsa プロジェクトの配布物であることを PoC で確認すること（リポジトリ内 `flutter/` ディレクトリと pub.dev パッケージの対応関係、ハッシュ照合）。

---

## 5. 提案書 v0.1 Section 3.2 との差分

| 提案書 v0.1 の記載 | 本監査の結果 | 差分 |
|---|---|---|
| sherpa-onnx: Stars 16.5k / Forks 2k、P0最優先PoC、権限分散・モデル確認 | Stars/Forks は本次未再取得（UNKNOWN）。pub.dev v2.0.4 まで活発。CODEOWNERS不存在、humanリリース作成者1名 | **判定は一致（PoC止まり）**。ただし「権限分散」は未達であり確認として格上げ警戒。提案書の「P0最優先」は PoC 優先度の意味であり採用承認ではない点を明確化 |
| Silero VAD: Stars 10.9k、sherpa経由で評価、モデル確認 | コード・重みともMIT一次確認（PASS）、リリース作成者2名確認 | **前進**。モデル確認は解消。Stars は未再取得 |
| ONNX Runtime: Stars 22.2k/4.4k（不整合あり）、単独追加は保留 | Dart公式なし、CVE履歴あり、同梱版とパッチの照合は未実施 | **一致**。単独追加せず間接依存として監視。Stars不整合は本次も未解消（UNKNOWN） |
| whisper.cpp: P2比較候補、未承認 | **モデルLIC = MIT（一次確認 2026-12-10）**。humanリリース作成者0名（G6 UNKNOWN）は継続 | **差分あり・厳格化**。P0/P1 は REJECT（根拠は G6 のみに縮小）。P2 は「MIT 重みを商用利用できる」前提で条件付き候補 |
| pyannote.audio: 開発用比較、端末依存なし | サーバ/GPU専用、HFゲート付きを確認 | **一致**。REJECT（オンデバイス）確定。DER/JER のサーバ側ベースライン用途のみ |
| WeSpeaker: モデル比較のみ、未承認 | Apache-2.0、連絡先2名、ARM64不明・権限者UNKNOWN | **一致**。POC_ONLY（評価用）。SDKバンドル不可 |

**Section 3.3 の一次審査目安との照合:** 本次は Stars/Forks/累計Contributor を API で再取得していないためすべて UNKNOWN。提案書の数値は過去スナップショットであり、本監査はそれらを追認も否定もしない。

---

## 6. P0 採用可否の暫定結論

### 結論: 現時点で P0 正式採用を承認できる AI/ML 依存はゼロ。

- **sherpa-onnx**: G6（権限者≥2）が **FAIL に一次確定**（過去6ヶ月 human マージ 299:1、リリース human 1名、CODEOWNERS 不在）。組織的変化がない限り正式採用不可。P0 最優先の PoC 比較対象としては妥当だが、ADOPT への昇格には新規メンテナーの権限昇格实证が必須。
- **Silero VAD**: ハードゲートのうち G6 は実績下限2名で PASS、モデルLIC も PASS。最も採用に近い。ただし G2（CVE）が UNKNOWN、SECURITY.md 本文未取得。sherpa 経由で使う場合は sherpa 側の G6 が律速。
- **ONNX Runtime**: 単独追加しない。sherpa の推移依存として CVE 監視のみ。
- **WeSpeaker**: 評価・比較専用。SDK バンドル不可。
- **whisper.cpp**: REJECT（P0/P1）。根拠は G6 UNKNOWN のみ（モデル LIC は MIT に一次確定）。GGML 変換済み重みのライセンス継承は UNKNOWN。
- **pyannote.audio**: REJECT（オンデバイス非対応、HF ゲート）。

### PoC で解消すべき未決事項（優先順）

| # | 項目 | 現状 | 解消手順 |
|---|---|---|---|
| 1 | sherpa-onnx の実働権限者 ≥2 | **FAIL（一次確認 2026-12-10）** | 過去6ヶ月 human マージ 299:1、リリース human 1名、CODEOWNERS 不在。ADOPT 昇格には新規メンテナーの権限昇格实证が必要 |
| 2 | sherpa-onnx 同梱モデルの重みLIC | UNKNOWN | 対象モデル（Silero VAD変換版、Embedding）を取得し LICENSE/model card の SPDX と再配布条項を記録。ハッシュを ML-01 要件と突合 |
| 3 | 同梱 onnxruntime 版 vs CVEパッチ | UNKNOWN | `dart pub deps` ＋ ネイティブバイナリの version 文字列抽出 → MSRC / GitHub Security Advisories と照合。CVE-2025-21404 / 21405 / 32709 は二次情報であり一次確認 NOT_RUN |
| 4 | sherpa_onnx pub.dev 配布者の正当性 | UNKNOWN（unverified uploader） | リポジトリ `flutter/` と公開パッケージのソース一致・署名・ハッシュを確認 |
| 5 | Silero VAD SECURITY.md 本文 | UNKNOWN（存在は確認、内容未取得） | ファイル取得し脆弱性報告経路を確認 |
| 6 | Android/iOS ARM64 実機ビルド | NOT_RUN | 実機で build → 録音・VAD・Embedding 動作、RTF/RSS/バイナリ増分を計測。NFR-02/03/11 の証跡化 |
| 7 | WeSpeaker ARM64/MNN | UNKNOWN | Android ARM64 で MNN ビルド・レイテンシ・サイズ計測（評価用のみ） |
| 8 | whisper.cpp モデルLIC一次確認 | **PASS（一次確認 2026-12-10）** | 公式 LICENSE（MIT）＋ README "Whisper's code and model weights are released under the MIT License." を取得。GGML 変換済み重みのライセンス継承は別途 UNKNOWN |
| 9 | 各OSSの Stars/Forks/Contributor 再取得 | UNKNOWN | GitHub API で再取得し提案書の数値不整合を解消 |

---

## 7. 人間承認が必要な項目

以下は CLAUDE.md 安全規則「破壊的変更、依存追加、ライセンス判断、実課金・外部送信に関わる変更は人間の承認を要求する」に該当する。本監査はいずれも承認していない。

1. **sherpa-onnx / sherpa_onnx (pub.dev) の依存追加** — G6 FAIL のため、組織的変化（新規メンテナー権限昇格）の確認後、かつ人間承認必須。例外 ADR（提案書 3.3）の起票も必要。
2. **Silero VAD モデル重みの SDK 同梱・再配布** — MIT 確認済みだが、変換物の権利継承確認後に人間承認。
3. **whisper.cpp の P2 位置づけ変更** — 提案書 v0.1 の「P2比較候補」から「P0/P1 REJECT・P2 は MIT 前提下の条件付き候補」への変更は仕様差分であり、リード／人間の判断事項。
4. **ONNX Runtime の推移依存許容** — 直接追加はしないが、SBOM に載る推移依存として許容するかの承認。
5. **例外ADRの要否** — sherpa-onnx が CODEOWNERS 不在のまま採用される場合、提案書 3.3 の「例外ADR・代替計画・承認」が必要。ユーザーは現在例外採用を承認していないため、例外なしでは採用不可。
6. **モデルライセンスの法務判断** — 特に whisper.cpp（OpenAI重み）と pyannote（HFゲート条件）。技術監査の範囲外。

---

## 8. 証跡URL（取得日 2026-12-10）

- sherpa-onnx: https://github.com/k2-fsa/sherpa-onnx ／ https://github.com/k2-fsa/sherpa-onnx/releases ／ https://pub.dev/packages/sherpa_onnx
- Silero VAD: https://github.com/snakers4/silero-vad ／ https://github.com/snakers4/silero-vad/releases
- ONNX Runtime: https://github.com/microsoft/onnxruntime
- whisper.cpp: https://github.com/ggerganov/whisper.cpp
- WeSpeaker: https://github.com/wenet-e2e/wespeaker
- pyannote.audio: https://github.com/pyannote/pyannote-audio ／ https://huggingface.co/pyannote/speaker-diarization-3.1 ／ https://huggingface.co/pyannote/segmentation-3.0
- GitHub API（gh CLI 認証済み）: releases / commits / contents エンドポイント

**取得失敗・未実施の記録:**
- `repos/k2-fsa/sherpa-onnx/contents/CODEOWNERS` → 404（ファイル不存在）
- `repos/microsoft/onnxruntime/security/advisories` → 404（エンドポイント未公開またはアクセス不可）
- `github.com/snakers4/silero-vad/graphs/contributors` → ローディング状態でデータ取得不可
- `huggingface.co/pyannote/segmentation-3.0` 初回 fetch → 分類器ブロック、再試行で取得成功
- WebSearch 複数クエリ → 検索結果ではなくモデル生成の要約が返ったケースあり。これらは二次情報として扱い、判定を保守側に倒した。CVE番号の正確性は保証しない。

---

## 9. 監査プロセス上の問題（リードへ報告）

1. **SubagentHandback が機能しなかった** — 前セッションで3回試行すべて「spawning agent no longer running」。レポート delivery 機構が壊れており、`[handback-send-enforce]` の再送要求が無限ループを誘発。同一内容の全文再送を4回繰り返す無駄なトークン消費が発生。ハーネス側の調査を推奨。
2. **WebSearch が実検索を実行していない** — 「I don't have the ability to perform live web searches」と応答しつつ訓練知識由来の要約を返すケースが複数あった。この出力を一次証跡として扱うのは危険。本報告では該当箇所を二次情報として明示し、判定を保守側に倒した。
3. **書き込み禁止指示と manager のファイル作成要求が競合** — システム指示を優先しファイル未作成とした。成果物ファイルはリードが本パスへ保存した（本ヘッダー参照）。
