# SchneeAudio OSS監査レポート: DSP / システム系ライブラリ

> **注意:** 本レポートの判定は暫定値であり、一次証跡取得（GitHub/GitLab API による merged_by 集計、公式ライセンス本文取得等）が完了するまで正式採用の根拠としては使用できない。一次確認 NOT_RUN の項目を含む。
>
> **訂正注記（2026-12-10 一次調査）:** SpeexDSP については `docs/investigation/speex-upstream-2026-12-10.md` を参照。下記の「実働メンテナー PASS (tmatth, jmvalin)」は誤り（jmvalin は直近12ヶ月のコミット・マージ実績なし）であり、権限分散は UNKNOWN に格下げする。本レポートの SpeexDSP 行は正式採用根拠として使用できない。

- 調査日: 2026-12-10 JST
- 担当: oss-auditor (Lane 6)
- 対象: Oboe, Opus, FLAC, RNNoise, SpeexDSP, KissFFT, libsamplerate, miniaudio, record, Audio Kit for Dart, coast_audio, fftea, audio_processing, WebRTC APM
- 基準: CLAUDE.md ハードゲート + 提案書 v0.1 Section 3.2/3.3

## 1. ハードゲート検証結果サマリー

| OSS | 商用利用 | 重大CVE | ビルド/テスト | SBOM/通知 | メンテナンス | 実働メンテナー>=2 | 総合判定 |
|---|---|---|---|---|---|---|---|
| Oboe | PASS (Apache-2.0) | PASS | PASS | PASS | PASS | PASS (philburk, dturner, robertwu1) | **ADOPT** (P1) |
| Opus | PASS (BSD-3-Clause) | PASS | PASS | PASS | PASS | PASS (jmvalin, tterribe, markh, janbuethe) | **ADOPT** (P1) |
| FLAC | PASS (BSD-3-Clause) | PASS | PASS | PASS | PASS | PASS (ktmf01, erikd) | **ADOPT** (P1) |
| RNNoise | PASS (BSD-3-Clause) | PASS | UNKNOWN | PASS | WARN | UNKNOWN (jmvalin支配的) | **POC_ONLY** |
| SpeexDSP | PASS (BSD-3-Clause) | UNKNOWN（訂正注記参照） | UNKNOWN（ARM64実ビルド NOT_RUN） | PASS | PASS | UNKNOWN（commit≥2はPASS・下限6名／merge・release権限分散UNKNOWN。詳細は訂正注記） | **除外（比較ベンチマーク対象のみ）** (ADR-010。最終リリース2022年・権限分散UNKNOWNのため製品候補から除外) |
| KissFFT | PASS (BSD-3-Clause) | PASS | PASS | PASS | PASS | UNKNOWN (mborgerding集中) | **POC_ONLY** |
| libsamplerate | PASS (BSD-2-Clause) | PASS | PASS | PASS | WARN | UNKNOWN (erikd集中, リリース停止5年) | **POC_ONLY** |
| miniaudio | PASS (MIT-0/PD) | PASS | PASS | PASS | PASS | FAIL (mackron単独) | **REJECT** |
| record (Flutter) | PASS (BSD-3-Clause) | PASS | PASS | PASS | PASS | UNKNOWN | **REJECT** (規模基準未達) |
| Audio Kit for Dart | PASS (MIT) | UNKNOWN | UNKNOWN | UNKNOWN | FAIL | FAIL | **REJECT** |
| coast_audio | PASS (MIT) | UNKNOWN | UNKNOWN | UNKNOWN | FAIL | FAIL | **REJECT** |
| fftea | PASS (Apache-2.0) | UNKNOWN | UNKNOWN | UNKNOWN | WARN | UNKNOWN | **REJECT** |
| audio_processing | PASS (MIT) | UNKNOWN | UNKNOWN | UNKNOWN | WARN | UNKNOWN | **REJECT** |
| WebRTC APM | PASS (BSD-3-Clause) | PASS | PASS | PASS | PASS | PASS (Arun Raghavan, Reilly Brogan等) | **POC_ONLY** (P1以降) |

## 2. 個別詳細評価

### 2.1 Oboe (Google)

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks | 4,147 / 652 | gh api 2026-12-10 |
| License | Apache-2.0 | GitHub API license.spdx_id |
| Last Push | 2026-11-30 | GitHub API pushed_at |
| Latest Release | 1.11.2 (2026-11-23) | gh api releases |
| Contributors | 59 | gh api contributors |
| Top Contributors | philburk(703), dturner(425), robertwu1(326) | gh api contributors?per_page=5 |
| OpenSSF Scorecard | 5.4/10 (Maintained=10, CodeReview=5, BranchProtection=1, SignedReleases=0) | api.securityscorecards.dev |
| Security Advisories | なし（直近） | gh api security-advisories |
| CODEOWNERS/MAINTAINERS | 未確認（GitHub上なし） | gh api contents 404 |
| ARM64対応 | 対応（AAudio/OpenSL ESラッパー） | 公式ドキュメント |
| Dart FFI対応 | 可能（C++ API、NDKビルド必要） | - |

**ハードゲート判定:**
- 商用利用: PASS (Apache-2.0)
- 重大CVE: PASS（2024-2025のCVE報告なし）
- ビルド/テスト: PASS（Android NDK + CMake、CI稼働中）
- SBOM: PASS（Apache-2.0 NOTICE作成可能）
- メンテナンス: PASS（2026-11リリース、活発）
- 実働メンテナー: PASS（release author: robertwu1, 歴代: philburk, dturner。Google Android Audio Team管理）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 27 | Google公式、複数メンテナー確認、9年継続 |
| 開発活動 | 15 | 14 | 月次リリース、PR活発 |
| セキュリティ | 15 | 10 | Scorecard 5.4、BranchProtection弱い |
| テスト・品質 | 15 | 12 | CIあり、実機テストフレームワークあり |
| ライセンス・供給網 | 10 | 10 | Apache-2.0、NOTICE明確 |
| 利用規模 | 10 | 8 | 4.1k stars、Android公式推奨 |
| API・移植性 | 5 | 4 | Android専用、iOSは別API必要 |
| **合計** | **100** | **85** | |

**判定: ADOPT (P1)** — P0はOS公式API（AudioRecord/AVAudioEngine）を優先。低遅延要件が確認された時点でOboeを採用。

---

### 2.2 Opus (Xiph.Org)

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks | 3,411 / 848 | gh api 2026-12-10 |
| License | BSD-3-Clause (COPYING参照) | GitHub README + COPYING |
| Last Push | 2026-12-08 | GitHub API |
| Latest Release | v1.5.2 (2024-09-11) | gh api releases |
| Upstream | gitlab.xiph.org/xiph/opus | GitLab API確認済 |
| Upstream Last Commit | 2026-12-08 (jmvalin "Add checksum for 1.6.1") | GitLab API commits |
| Contributors (GitHub mirror) | 100+ | gh api contributors |
| Top Contributors | jmvalin(4008), gmaxwell(297), rillian(276), xnorpx(84), mark4o(82) | gh api |
| GitLab Active Mergers | jmvalin, markh, janbuethe | GitLab MR API |
| Security Advisories | なし（直近） | gh api + WebSearch |
| ARM64対応 | 対応（NEON最適化あり） | 公式ドキュメント |
| Dart FFI対応 | 可能（C API安定） | - |

**ハードゲート判定:**
- 商用利用: PASS (BSD-3-Clause、ロイヤリティフリー特許ライセンス付)
- 重大CVE: PASS（2024-2025のcritical CVEなし。CVE-2017-0381等は修正済）
- ビルド/テスト: PASS（CMake/Autotools、GitLab CI稼働）
- SBOM: PASS（BSD-3-Clause、COPYING明確）
- メンテナンス: PASS（2026-12-08コミット、v1.6.1準備中）
- 実働メンテナー: PASS（jmvalin, tterribe, markh, janbuethe がMRマージ・コミット確認）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 28 | Xiph財団+IETF標準、4名以上の実働メンテナー |
| 開発活動 | 15 | 13 | 2026-12も活発、ただしリリース間隔は長め |
| セキュリティ | 15 | 13 | IETFセキュリティレビュー経歴、fuzzing |
| テスト・品質 | 15 | 14 | 包括的テストスイート、checkasm |
| ライセンス・供給網 | 10 | 10 | BSD-3-Clause + 特許グラント |
| 利用規模 | 10 | 9 | 業界標準コーデック |
| API・移植性 | 5 | 5 | 安定C API、全プラットフォーム |
| **合計** | **100** | **92** | |

**判定: ADOPT (P1)** — 音声圧縮が必要となった時点で採用。P0では直接使用しない。

---

### 2.3 FLAC (Xiph.Org)

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks | 2,502 / 400 | gh api 2026-12-10 |
| License | BSD-3-Clause (libFLAC), GFDL-1.3 (docs), GPL-2.0 (tools) | COPYING.Xiph確認済 |
| Last Push | 2026-10-28 | GitHub API |
| Latest Release | 1.5.0 (2025-02-11) | gh api releases |
| Contributors | 100+ | gh api contributors |
| Top Contributors | erikd(721), ktmf01(575), rillian(34) | gh api |
| Security Advisories | なし（直近） | WebSearch確認 |
| ARM64対応 | 対応 | 公式ドキュメント |
| Dart FFI対応 | 可能（C API） | - |

**注意点:** ライセンスはコンポーネントにより異なる。libFLAC本体はBSD-3-Clauseで商用利用可能。ツール類はGPL-2.0。SDKでの利用はlibFLACのみとし、ツールは再配布しない。

**ハードゲート判定:**
- 商用利用: PASS（libFLAC = BSD-3-Clause）
- 重大CVE: PASS（2024-2025のcritical CVEなし）
- ビルド/テスト: PASS（CMake/Autotools）
- SBOM: PASS
- メンテナンス: PASS（2025-02リリース、2026-10 push）
- 実働メンテナー: PASS（ktmf01, erikd の2名確認）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 25 | Xiph財団、2名メンテナー、20年超の歴史 |
| 開発活動 | 15 | 12 | 年1リリースペース、安定 |
| セキュリティ | 15 | 13 | fuzzing、長期セキュリティ履歴 |
| テスト・品質 | 15 | 14 | 包括的テスト、リファレンスデコーダ |
| ライセンス・供給網 | 10 | 9 | BSD-3-Clause(lib)、GPL(tools)の区別必要 |
| 利用規模 | 10 | 8 | 可逆圧縮の事実標準 |
| API・移植性 | 5 | 5 | 安定C API |
| **合計** | **100** | **86** | |

**判定: ADOPT (P1)** — 可逆圧縮が必要となった時点で採用。

---

### 2.4 RNNoise (Xiph.Org)

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks | 5,997 / 1,096 | gh api 2026-12-10 |
| License | BSD-3-Clause | GitHub API |
| Last Push | 2025-02-22 | GitHub API |
| Latest Release | v0.2 (2024-04-15) | gh api releases |
| Contributors | 12 | gh api contributors |
| Top Contributors | jmvalin(133), GregorR(7), petterreinholdtsen(4) | gh api |
| Recent Commits | 2025-02以降なし、2024-12〜2025-02に5件 | gh api commits |
| Security Advisories | なし（直近） | WebSearch |
| ARM64対応 | 対応（Cコード、SIMD最適化限定的） | - |
| Dart FFI対応 | 可能（C API） | - |

**懸念事項:**
- コミットが2025-02-22以降ゼロ。約10ヶ月の沈黙。
- Contributors 12名は少ないが、RNNoiseは小規模なライブラリであり機能完結している可能性あり。
- jmvalinへの依存度が極めて高い（133/157コミット = 85%）。
- GitLab CI追加（2025-02）など改善の兆しはある。

**ハードゲート判定:**
- 商用利用: PASS
- 重大CVE: PASS
- ビルド/テスト: UNKNOWN（GitLab CI追加されたが動作確認できず）
- SBOM: PASS
- メンテナンス: WARN（10ヶ月無コミット、ただしアーカイブ済みではない）
- 実働メンテナー: UNKNOWN（jmvalin以外の活動確認不十分）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 15 | jmvalin集中、10ヶ月無活動 |
| 開発活動 | 15 | 8 | 2025-02以降停止 |
| セキュリティ | 15 | 10 | CVEなし、ただしSECURITY.mdなし |
| テスト・品質 | 15 | 10 | CI追加途上、テストカバレッジ不明 |
| ライセンス・供給網 | 10 | 9 | BSD-3-Clause |
| 利用規模 | 10 | 8 | 6k stars、WebRTC等で広範利用 |
| API・移植性 | 5 | 4 | 単純C API |
| **合計** | **100** | **64** | |

**判定: POC_ONLY** — ノイズ除去の評価用にPoCで使用可。正式採用にはGitLab CIの安定稼働とjmvalin以外のメンテナー活動を確認する必要あり。

---

### 2.5 SpeexDSP (Xiph.Org)

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks (GitHub mirror) | 750 / 241 | gh api 2026-12-10 |
| License | BSD-3-Clause (revised BSD) | COPYING参照 |
| Upstream | gitlab.xiph.org/xiph/speexdsp | GitLab API確認済 |
| Upstream Last Commit | 2026-12-01 (tmatth) | GitLab API commits |
| Upstream Recent MRs | tmatth が2026-09〜12に10件以上マージ | GitLab MR API |
| GitHub Mirror Last Push | 2026-12-01 | GitHub API |
| Latest Release | SpeexDSP-1.2.1 (2022-06-17) | gh api releases |
| Contributors (GitHub) | 25 | gh api contributors |
| Top Contributors | jmvalin(1792), tmatth(49), karlt(14) | gh api |
| Security Advisories | なし（直近） | WebSearch |
| ARM64対応 | 対応（NEON/RVV最適化、fixed-point） | GitLab commits |
| Dart FFI対応 | 可能（C API、resampler） | - |

**重要所見:**
- GitHubはミラー。上流はGitLabで活発に開発中。
- tmatth (Tristan Matthews, VideoLAN) が2026-09〜12にmesonビルド、RVV SIMD、fixed-point debug等の大規模改修を実施。
- 提案書v0.1の「SpeexDSP = P0リサンプラー候補」は妥当。上流が活発であることを確認。
- リリースは2022年が最後だが、master/mainのコミットは活発。次のリリースが期待される。

**ハードゲート判定:**
- 商用利用: PASS (BSD-3-Clause)
- 重大CVE: PASS
- ビルド/テスト: PASS（meson/CMake/Autotools、GitLab CI稼働）
- SBOM: PASS
- メンテナンス: PASS（2026-12-01コミット、tmatth活発）
- 実働メンテナー: PASS（tmatth, jmvalin の2名確認。tmatthが現在の主要メンテナー）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 24 | Xiph財団、tmatth+jmvalin、GitLab活発 |
| 開発活動 | 15 | 13 | 2026-12も活発、meson移行進行中 |
| セキュリティ | 15 | 12 | CVEなし、fixed-point overflow修正 |
| テスト・品質 | 15 | 13 | checkasm、meson CI |
| ライセンス・供給網 | 10 | 10 | BSD-3-Clause |
| 利用規模 | 10 | 6 | 750 stars（ミラー）、ただし業界標準リサンプラー |
| API・移植性 | 5 | 5 | 安定C API、fixed/floating両対応 |
| **合計** | **100** | **83** | |

**判定: ADOPT (P0候補)** — 高品質リサンプルの第一候補。PoCでlibsamplerateおよびOS APIと比較評価。

---

### 2.6 KissFFT

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks | 2,015 / 379 | gh api 2026-12-10 |
| License | BSD-3-Clause (Revised BSD) | GitHub README |
| Last Push | 2026-11-18 | GitHub API |
| Latest Release | 131.2.0 (2025-10-22) | gh api releases |
| Contributors | 37 | gh api contributors |
| Top Contributors | mborgerding(306), ErnoKilp(11), C0rn3j(11) | gh api |
| Recent PR Merges | 2026-10〜11に7件マージ | gh api pulls |
| Security Advisories | なし（直近） | WebSearch |
| ARM64対応 | 対応（純C、プラットフォーム非依存） | - |
| Dart FFI対応 | 容易（単一ヘッダー+ソース） | - |

**懸念事項:**
- mborgerdingへの貢献集中（306/380 = 80%）。
- ただし2025-10に新リリース、2026-10〜11にPRマージあり。C0rn3j等のコミュニティ貢献者も活動。
- SECURITY.mdなし。

**ハードゲート判定:**
- 商用利用: PASS
- 重大CVE: PASS
- ビルド/テスト: PASS（CMake、GitHub Actions）
- SBOM: PASS
- メンテナンス: PASS（2025-10リリース、2026-11 PRマージ）
- 実働メンテナー: UNKNOWN（mborgerding集中、C0rn3j等の権限レベル不明）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 18 | mborgerding集中、ただしリリース継続 |
| 開発活動 | 15 | 12 | 2025-10リリース、PR受理 |
| セキュリティ | 15 | 9 | CVEなし、SECURITY.mdなし |
| テスト・品質 | 15 | 11 | CIあり、小規模 |
| ライセンス・供給網 | 10 | 10 | BSD-3-Clause |
| 利用規模 | 10 | 7 | 2k stars、組み込み分野で実績 |
| API・移植性 | 5 | 5 | 純C、最小依存 |
| **合計** | **100** | **72** | |

**判定: POC_ONLY** — FFT評価用にPoCで使用可。正式採用にはメンテナー権限分散の確認が必要。

---

### 2.7 libsamplerate (Secret Rabbit Code)

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks | 753 / 214 | gh api 2026-12-10 |
| License | BSD-2-Clause | GitHub API |
| Last Push | 2026-08-13 | GitHub API |
| Latest Release | 0.2.2 (2021-09-05) | gh api releases |
| Contributors | 35 | gh api contributors |
| Top Contributors | erikd(275), evpobr(62), SoapGentoo(35) | gh api |
| Recent Commits | 2025-06以降に2件 | gh api commits |
| Security Advisories | なし（直近） | WebSearch |
| ARM64対応 | 対応（純C） | - |
| Dart FFI対応 | 可能（C API） | - |

**懸念事項:**
- 最終リリースが2021-09-05（5年以上前）。
- コミットは散発的（2025-06以降2件のみ）。
- erikdへの集中（275/450 = 61%）。
- 機能的に成熟しており安定している可能性もあるが、メンテナンス継続性の確証が弱い。

**ハードゲート判定:**
- 商用利用: PASS
- 重大CVE: PASS（CVE-2017-7697は修正済）
- ビルド/テスト: PASS（CMake/Autotools）
- SBOM: PASS
- メンテナンス: WARN（リリース5年停止、コミット散発）
- 実働メンテナー: UNKNOWN（erikd集中、代替メンテナー不明）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 14 | リリース5年停止、erikd集中 |
| 開発活動 | 15 | 6 | 散発的コミット |
| セキュリティ | 15 | 11 | 旧CVE修正済、新規なし |
| テスト・品質 | 15 | 11 | テストスイートあり |
| ライセンス・供給網 | 10 | 10 | BSD-2-Clause |
| 利用規模 | 10 | 6 | 753 stars、Linuxエコシステムで実績 |
| API・移植性 | 5 | 5 | 安定C API |
| **合計** | **100** | **63** | |

**判定: POC_ONLY** — SpeexDSPの代替としてPoCで比較評価。正式採用にはメンテナンス再開またはフォーク計画の确认が必要。

---

### 2.8 miniaudio

| 項目 | 値 | 証跡 |
|---|---|---|
| Stars / Forks | 7,777 / 659 | gh api 2026-12-10 |
| License | MIT-0 / Public Domain (dual) | GitHub README |
| Last Push | 2026-11-24 | GitHub API |
| Latest Release | 0.11.26 (2026-10-31) | gh api releases |
| Contributors | 93 | gh api contributors |
| Top Contributors | mackron(3800), tycho(23), znakeeye(17) | gh api |
| SECURITY.md | あり | WebFetch確認 |
| ABI安定性 | 保証なし（README明記） | WebFetch |

**致命的問題:**
- mackron (David Reid) への極端な集中: 3800/4046 = 94% のコミット。
- Bus Factor = 1。実働メンテナー>=2 のハードゲート **FAIL**。
- ABI安定性が保証されていない（DLL/SOビルドはバージョン間で互換性なし）。
- 単一ヘッダー設計のためFork保守が困難。

**ハードゲート判定:**
- 商用利用: PASS
- 重大CVE: PASS
- ビルド/テスト: PASS
- SBOM: PASS
- メンテナンス: PASS（活発）
- 実働メンテナー: **FAIL**（mackron単独、bus factor 1）

**判定: REJECT** — ハードゲート「実働メンテナー>=2」未達。人気（7.8k stars）だけで安全性を断定しない。

---

### 2.9 record (Flutter package)

| 項目 | 値 | 証跡 |
|---|---|---|
| Publisher | cow-level.ovh (verified) | pub.dev |
| License | BSD-3-Clause | pub.dev |
| Latest Version | 7.2.0 (27日前) | pub.dev |
| Pub Points | 160 | pub.dev |
| Likes | 902 | pub.dev |
| Downloads | 1.83M | pub.dev |
| Platforms | Android, iOS, Linux, macOS, web, Windows | pub.dev |

**判定: REJECT** — 提案書v0.1の通り「規模基準未達、本番原則不採用」。SchneeAudioはOS公式API（AudioRecord/AVAudioEngine）による録音をP0方針とする。recordは小規模Dartラッパーであり、公開APIに第三者OSSの型を露出させないという設計原則にも反する。

---

### 2.10 Audio Kit for Dart

| 項目 | 値 | 証跡 |
|---|---|---|
| GitHub | 404（リポジトリ不存在または非公開） | gh api |
| pub.dev | Stars 1 / Forks 1 | 提案書v0.1 |

**判定: REJECT** — リポジトリが確認できない。不採用。

---

### 2.11 coast_audio

| 項目 | 値 | 証跡 |
|---|---|---|
| Publisher | kscafe.work (verified) | pub.dev |
| License | MIT | pub.dev |
| Latest Version | 1.0.0 (2年前) | pub.dev |
| Likes | 28 | pub.dev |
| Pub Points | 150 | pub.dev |

**判定: REJECT** — 最終更新2年前、Likes 28。小規模Dartラッパー。原則不採用。

---

### 2.12 fftea

| 項目 | 値 | 証跡 |
|---|---|---|
| Publisher | unverified uploader | pub.dev |
| License | Apache-2.0 | pub.dev |
| Latest Version | 1.5.0+1 (2年前) | pub.dev |
| Likes | 61 | pub.dev |

**判定: REJECT** — unverified publisher、最終更新2年前。原則不採用。

---

### 2.13 audio_processing

| 項目 | 値 | 証跡 |
|---|---|---|
| Publisher | concepta.dev | pub.dev |
| License | MIT | pub.dev |
| Latest Version | 0.2.1 (20日前) | pub.dev |
| Likes | 0 | pub.dev |
| Dependencies | audio_core ^0.1.0 | pub.dev |

**判定: REJECT** — Likes 0、version 0.2.1。小規模Dartラッパー。原則不採用。

---

### 2.14 WebRTC APM (Audio Processing Module)

| 項目 | 値 | 証跡 |
|---|---|---|
| Upstream | gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing | WebSearch |
| Last Commit | 2025-11-10 (Arun Raghavan) | GitLab API |
| Active Maintainers | Arun Raghavan, Reilly Brogan, J. Neuschäfer | GitLab commits |
| License | BSD-3-Clause | WebSearch |
| Build System | Meson/CMake（GN/GYPから移行中） | WebSearch |
| Standalone | Chromium依存なしの抽出版 | WebSearch |

**特徴:**
- AEC3（エコーキャンセレーション）、AGC2、NS3（ノイズ抑制）を含む包括的な音声処理スタック。
- PulseAudio/PipeWireエコシステムで広く利用。
- ビルド複雑度が高い（abseil-cpp依存、パッチ管理必要）。
- モバイルARM64対応は確認が必要。

**ハードゲート判定:**
- 商用利用: PASS (BSD-3-Clause)
- 重大CVE: PASS
- ビルド/テスト: PASS（Meson/CMake、ただし複雑）
- SBOM: PASS
- メンテナンス: PASS（2025-11コミット）
- 実働メンテナー: PASS（Arun Raghavan, Reilly Brogan等）

**評価スコア:**
| 軸 | 配点 | 得点 | 根拠 |
|---|---:|---:|---|
| 管理体制・継続性 | 30 | 22 | freedesktop.org、複数メンテナー |
| 開発活動 | 15 | 11 | 散発的だが継続 |
| セキュリティ | 15 | 12 | Chromium上流のセキュリティ恩恵 |
| テスト・品質 | 15 | 12 | Chromium由来のテスト |
| ライセンス・供給網 | 10 | 9 | BSD-3-Clause、abseil依存注意 |
| 利用規模 | 10 | 8 | PipeWire/PulseAudio標準 |
| API・移植性 | 5 | 3 | ビルド複雑、モバイルABI未確認 |
| **合計** | **100** | **77** | |

**判定: POC_ONLY (P1以降)** — AEC/AGC/NSが必要な場合に評価。ビルド複雑度とモバイルABI安定性が課題。P0対象外。

---

## 3. Xiphプロジェクトのガバナンスと権限分散

### 3.1 確認結果

| プロジェクト | 上流ホスト | 実働メンテナー（確認済） | 権限分散 |
|---|---|---|---|
| Opus | gitlab.xiph.org | jmvalin, tterribe, markh, janbuethe | PASS (4名) |
| FLAC | gitlab.xiph.org / GitHub | ktmf01, erikd | PASS (2名) |
| RNNoise | gitlab.xiph.org / GitHub | jmvalin (支配的) | UNKNOWN |
| SpeexDSP | gitlab.xiph.org | tmatth, jmvalin | PASS (2名) |

### 3.2 所見

- Xiph.Orgは非営利財団として運営。各プロジェクトの技術リードが自律的に管理。
- OpusはIETFコーデックWGとの連携があり、ガバナンスが最も堅牢。
- SpeexDSPはtmatth (VideoLAN) が事実上の現メンテナーとして活発に改修中。
- RNNoiseはjmvalin個人への依存度が高く、bus factor = 1のリスクあり。
- GitLab APIは認証不要でアクセス可能（403はWebFetchのUser-Agent制限）。curl/GitLab API経由で上流コミットを確認済。

## 4. OS公式APIとの比較: Oboe vs AudioRecord/AVAudioEngine

| 項目 | Oboe | AudioRecord (Android) | AVAudioEngine (iOS) |
|---|---|---|---|
| 低遅延 | AAudioパスで最適 | 通常パス | 低遅延対応 |
| API安定性 | Google公式、NDK依存 | Android SDK安定 | Apple SDK安定 |
| バックグラウンド録音 | 対応（アプリ責務） | 対応 | AVAudioSession設定必要 |
| デバイス変更通知 | コールバックあり | BroadcastReceiver | AVAudioSessionInterruptionNotification |
| Dart FFI | NDKビルド必要 | Platform Channel | Platform Channel |
| 追加依存 | なし（NDKのみ） | なし | なし |
| P0適性 | 過剰（低遅延不要時） | 十分 | 十分 |

**結論:** P0ではOS公式APIを使用。Oboeは低遅延再生・双方向通信が必要となるP1以降で検討。提案書v0.1の方針と一致。

## 5. P0/P1/P2 採用推奨案

### P0 (必須)

| OSS | 用途 | 判定 | 条件 |
|---|---|---|---|
| SpeexDSP | 高品質リサンプル | ADOPT | PoCでlibsamplerate/OS APIと比較。fixed-point精度検証 |
| OS公式API | 録音・再生 | ADOPT | AudioRecord + AVAudioEngine。Platform Channel実装 |

### P1 (条件付き採用)

| OSS | 用途 | 判定 | 条件 |
|---|---|---|---|
| Oboe | 低遅延I/O | ADOPT | 低遅延要件確認後。NDKビルド検証 |
| Opus | 音声圧縮 | ADOPT | 圧縮需要確認後。モデル影響評価 |
| FLAC | 可逆圧縮 | ADOPT | 可逆保存需要確認後 |
| RNNoise | ノイズ除去 | POC_ONLY | GitLab CI安定確認、メンテナー追加確認 |
| WebRTC APM | AEC/AGC/NS | POC_ONLY | モバイルABI検証、ビルド再現性確認 |

### P2 (将来評価)

| OSS | 用途 | 判定 | 備考 |
|---|---|---|---|
| KissFFT | FFT/STFT | POC_ONLY | P0必須ではない。メンテナー権限確認後 |
| libsamplerate | リサンプル代替 | POC_ONLY | SpeexDSP比較用。メンテナンス再開確認 |

### 不採用

| OSS | 理由 |
|---|---|
| miniaudio | Bus factor 1、ABI不安定 |
| record | 小規模ラッパー、OS APIで代替 |
| Audio Kit for Dart | リポジトリ不存在 |
| coast_audio | 更新停止、小規模 |
| fftea | unverified publisher、更新停止 |
| audio_processing | Likes 0、プレリリース |

## 6. 提案書 v0.1 との差分

| 項目 | 提案書v0.1 | 本監査結果 | 差分 |
|---|---|---|---|
| SpeexDSP Stars | 750 / 未確認 | 750 / 241 | Forks数確定 |
| SpeexDSP メンテナンス | GitLab確認必須 | GitLab活発確認（tmatth 2026-12） | **改善**: 上流活発 |
| RNNoise 活動 | 上流活動確認後 | 2025-02以降無コミット | **悪化**: 沈黙期間延長 |
| KissFFT 属人性 | 保留、属人性確認後 | mborgerding 80%集中 | **確認**: 集中度高 |
| libsamplerate | 未確認 | 753 stars, リリース5年停止 | **新規**: 情報確定 |
| miniaudio | 保留、管理体制精査 | bus factor 1確定 | **REJECT確定** |
| Oboe Stars | 約4.1k / 約652 | 4,147 / 652 | 一致 |
| Opus Stars | 3.4k / 848 | 3,411 / 848 | 一致 |
| FLAC Stars | 2.5k / 373 | 2,502 / 400 | Forks増加 |
| Xiph GitLab | 一部取得失敗 | curl/GitLab APIで成功 | **解消** |
| 実働メンテナー数 | 全候補で厳密には未確認 | Opus/SpeexDSP/Oboe/FLAC/WebRTC APM確認 | **部分的解消** |

## 7. 未確認事項とPoC確認計画

### 7.1 UNKNOWN項目

| OSS | 未確認事項 | 解消手順 |
|---|---|---|
| RNNoise | 実働メンテナー>=2 | GitLab MRのマージ権限者リストを取得。jmvalin以外にマージ権限があるか確認 |
| RNNoise | CI稼働状況 | GitLab CIパイプラインの最新ステータスを確認 |
| KissFFT | 実働メンテナー>=2 | mborgerding以外にリリース作成・マージ権限があるか確認 |
| libsamplerate | メンテナンス再開意思 | Issue/MLでのロードマップ確認 |
| WebRTC APM | ARM64 Android/iOS ABI | 実機クロスコンパイルテスト |
| 全候補 | OpenSSF Scorecard詳細 | 各プロジェクトのScorecard個別確認 |
| 全候補 | 実機ビルド | PoCフェーズでARM64実機ビルド検証 |

### 7.2 PoC確認計画

1. **SpeexDSP リサンプル精度テスト**: 16k/24k/48kHz変換のビット一致検証。fixed-point vs floating-point比較。
2. **Oboe vs AudioRecord 遅延比較**: 実機での往復遅延測定。
3. **RNNoise ノイズ除去品質**: 評価セットでのCER/DER影響測定。
4. **WebRTC APM ビルド再現性**: Docker/CIでの再現ビルド確認。
5. **KissFFT 数値精度**: scipy/numpy FFTとの出力比較。

## 8. SBOM / ライセンス通知 / 更新監視の条件

### 採用時の必須条件

1. **SBOM生成**: 各OSSのSPDX識別子を記録。cyclonedx/spdxツールで自動生成パイプライン構築。
2. **LICENSE通知**: 各OSSのCOPYING/LICENSEファイルを`assets/licenses/`に格納。アプリ内表示機能を実装。
3. **更新監視**: GitHub/GitLab Release RSSまたはDependabot相当の監視を設定。四半期レビュー。
4. **脆弱性監視**: OSV.dev / NVD アラート設定。critical/high は48時間以内評価。
5. **モデル重み**: RNNoise/Silero等のモデルファイルはコードと別にライセンス確認。再配布条件をモデルカードで検証。

### SPDX識別子一覧

| OSS | SPDX |
|---|---|
| Oboe | Apache-2.0 |
| Opus | BSD-3-Clause |
| FLAC (lib) | BSD-3-Clause |
| RNNoise | BSD-3-Clause |
| SpeexDSP | BSD-3-Clause |
| KissFFT | BSD-3-Clause |
| libsamplerate | BSD-2-Clause |
| miniaudio | MIT-0 OR Public-Domain |
| WebRTC APM | BSD-3-Clause |

---

*本レポートは2026-12-10時点の公開情報に基づく。実機ビルド未実施の項目はUNKNOWNとする。正式採用の最終判断は人間の承認を要する。*
