# SchneeAudio 技術調査・要件定義・開発提案書 v0.2

- 版: v0.2（Draft / PoC承認用）
- 調査日: 2026-12-10 JST（v0.1 同日改訂。設計・監査フェーズ Phase A/B/C の成果を反映）
- 対象: Android / iOS向けオンデバイス音声処理SDK（Dart First）
- 決裁事項: OSS採用方針、P0スコープ、PoC合否基準、開発着手条件
- 基準文書: `docs/technical-proposal-v0.1.md`（PR #1）。本 v0.2 はそれを根拠付きで改訂した改訂版であり、v0.1 を無条件に正とはしない。

## 変更履歴（v0.1 → v0.2）

| 章 | 主な変更 |
|---|---|
| 全体 | 設計フェーズ Phase A/B/C（6レーン並列調査・設計）の成果を反映。相互レビュー指摘1〜8を解消済み |
| 1 | OSS監査の一次証跡取得結果（sherpa-onnx G6=FAIL 確定等）を反映。P0開始ゲートの現状を NO-GO 条件付きで明記 |
| 3 | OSS一次審査表に監査レポートの確定値/暫定値を注記。採用ゲートの配点は「提案値（人間承認待ち）」と明示 |
| 4 | ADR-009（FFI 直接使用）を反映。「必要時FFI」→「P0 で FFI 必須」に更新。パッケージ構成に公開インターフェース型の帰属を明記 |
| 5 | データ契約を Core 契約 v0.2-draft rev.3 に追従（C-01/02/03 解決、resamplerDelaySamples 契約、パイプライン間インターフェース5型の追加） |
| 6 | 検証実験系列 B0〜B5 を benchmark-plan.md に移管した旨を明記 |
| 7 | NFR-01〜11 の測定手順を benchmark-plan.md / test-strategy-and-fixtures.md に移管。全数値は「提案値（人間承認待ち）」であることを明記 |
| 8 | security-validation-plan.md への参照を追加。OSS 監査結果の暫定値扱いを明記 |
| 9 | 開発計画に設計フェーズの実績を追記（本実装は未着手） |
| 10 | P0開始判定ゲートに「AI/ML依存の G6 解消または P0 スコープ縮小」を追加 |
| 11 | ADR-001〜009 の一覧に更新（ADR-009 追加、ADR-004 改訂、ADR-005 起草完了） |
| 12 | C-01〜C-05 のステータス更新、人間承認待ち事項の一覧を追加 |
| 13 | 設計・監査・検証・ADR 各文書への出典パスを追加 |

## 1. エグゼクティブサマリー

**v0.2 での変更点:** OSS監査の一次証跡取得結果を反映（sherpa-onnx G6=FAIL 確定、whisper モデル重み LIC=PASS(MIT) 確定）。P0開始ゲートの現状判定を NO-GO 条件付きで明記。ADR-009（FFI 直接使用）の起票を反映。

SchneeAudioは、録音・音声変換・音響解析・音声AI前後処理をモバイル端末上で共通化するSDKとする。クラウドAPIの呼出し、バックエンド、通信、認証、課金は対象外とする。利用アプリはSDKが返した派生音声・区間マップ・品質指標を任意の処理先に利用できる。

推奨案は、薄いPure Dartコアを独自実装し、複雑な数値計算やAI推論を成熟したOSSまたはOS公式機能で実現する構成である。小規模なDartラッパーへの依存を避ける。高人気のOSSも、メンテナーの権限分散・ライセンス・実機動作が確認されるまでは正式採用しない。まずPoCを承認し、P0本実装の決裁は別途行う。

**P0開始ゲートの現状（2026-12-10）:** 正式採用可能なAI/ML依存は**ゼロ**であり、「全依存ハードゲート合格」は未達。NO-GO 条件として ADR-003 / ADR-007 に明記されている。P0 で AI/ML を必要とする機能（ML-01/ML-02）は、sherpa-onnx の G6（実働権限者≥2）が一次証跡取得で **FAIL** に確定したため、現状のままでは開始できない。代替として (a) P0 スコープから VAD/Embedding を除外する縮小スコープ、(b) 権限分散の実現を待つ延期、(c) 人間による例外承認 ADR（ADR-003 所定）のいずれかを人間が選択する必要がある。

**事実／提案／未確認の区別:** 本書のOSS規模は公開ページの取得時点の概数。性能目標、工数、閾値、OS下限は設計提案であり実測ではない。実際のマージ・リリース権限者数のうち sherpa-onnx のみ一次証跡取得済み（FAIL 確定）。モデル再配布条件のうち whisper モデル重みのみ一次確認済み（PASS）。他の権限者数・モデル再配布条件・端末性能は未確定。

## 2. 目的・スコープ

**v0.2 での変更点:** 変更なし（ADR-001 / ADR-006 の参照を追加）。

### 2.1 利用シナリオ

| 用途 | 共通処理 | SDK外 |
|---|---|---|
| 議事録・字幕 | VAD、圧縮、分割、区間復元、話者ID統合 | ASR/話者分離API送信、要約 |
| ボイスレコーダー | PCM、波形、長時間ファイル、編集 | UI、同期・バックアップ |
| 音声編集 | 変換、ゲイン、ミキシング、切断・結合 | 編集プロジェクト管理 |
| 音声対話 | 低遅延入力、VAD、AEC、割込みイベント | LLM、通話セッション、ネットワーク |
| ローカル音声AI | 特徴量、Embedding、Diarization、将来ASR/TTS | 業務ロジック |

### 2.2 対象外（MUST NOT）

外部通信（テレメトリ・モデル自動ダウンロードを含む）、プロバイダーアダプター、クラウドルーティング、認証、課金、ユーザー／テナント管理、独自モデル学習、独自推論ランタイム、一般的な動画処理、VoIPシグナリング。P0ではDAW級編集、ハードリアルタイムDSP、完全オフラインASR/TTSも対象外。ローカルモデルはアプリからパスまたはアセットとして供給する。根拠: `docs/adr/adr-001-on-device-no-network.md`（On-device only / No network）。

### 2.3 前提

- Android 11（API 30）以降、iOS 15以降、ARM64を暫定検証範囲とする。Flutter/Dartおよび各OSSが要求する最小バージョンの交差をPoCで確認し、必要ならADRで変更する。Android 32bitは未確定。
- 最低性能端末は4コア、RAM 3GBのAndroid実機。CPUの種類・OS・温度・空きメモリも記録する。
- Flutter非依存処理はDart VM/AOT上でテストする。Web/デスクトップは初期対象外。
- 既存OSSのコードとモデル重みの権利を別々に確認する。SDKライセンスはApache-2.0候補。
- アプリが原音保管・録音権限・外部送信同意を決定する。SDKは録音の欠落を隠さない。根拠: `docs/adr/adr-006-source-audio-first-non-destructive.md`（原音優先・非破壊派生処理）。

## 3. 調査計画と結果

**v0.2 での変更点:** OSS一次審査表に監査レポート（`docs/investigation/`）の確定値/暫定値を反映。採用ゲートの配点は「提案値（人間承認待ち）」と明示（ADR-003 に移管）。一次証跡取得済み3項目の結果を反映。

### 3.1 検索戦略 v1

一次情報: GitHub/GitLab公式リポジトリ、pub.dev、Dart/Flutter・Android・Apple公式ドキュメント、モデルカード、OpenSSF、CHAOSS。検索語（日英）: `Flutter Dart 音声処理 ライブラリ DSP`, `Dart audio processing graph PCM`, `Flutter local speaker diarization sherpa onnx`, `Android Oboe AudioRecord iOS AVAudioEngine`, `Opus FLAC RNNoise SpeexDSP FFT resampler OSS`, `OSS メンテナー 属人性 CHAOSS bus factor`, `OpenSSF Scorecard maintained`, `Dart FFI ffigen native assets`。探索対象は20候補を目安とし、主要候補の公式情報を確認。上流とラッパーを別評価し、ミラーと本体を重複集計しない。

自己評価: Coverage=中〜高（主要機能を網羅）、Recall=中（企業内実績・非GitHub系未網羅）、Precision=中（公開規模は確認、権限者数は未確認）、Feasibility=中（実機ビルド未実施）。v2ではGitHub contributorsページ、マージ済みPR、リリースとXiph上流GitLabを確認する方針へ拡張。今回contributorsページおよびGitLabの一部取得に失敗し、正確なメンテナー数はunknownとする。PoC時に公式APIおよび公開ログを取得して補完する。正式採用の判定は未実施。

**v0.2 補足（Phase A/B/C の拡張調査）:** Lane 6 の OSS 監査（`docs/investigation/oss-audit-dsp-system.md`, `oss-audit-ai-ml.md`）で、GitHub API による merged_by / release author 集計、CODEOWNERS 存在確認、公式ライセンス本文取得を実施した。うち3項目は一次証跡として確定し、残りは暫定値として扱う（後述 3.2）。

### 3.2 OSS一次審査

**v0.2 での変更点:** 判定列に監査結果を反映。一次証跡取得済み3項目（sherpa-onnx G6、whisper モデル重み LIC、pyannote コード/モデル重み LIC）は確定値、それ以外は暫定値（一次確認 NOT_RUN）。

**注記（全行共通）:** 表の Stars / Forks は公開ページの丸め表示または取得元の過去スナップショット。判定のうち「暫定」と記した行は、OSS 監査レポートの判定が暫定値（一次確認 NOT_RUN）であり、正式採用の根拠として使用できない。確定値は「一次確認済み」と記した行のみ。

| 候補 | Stars / Forks（概数） | 用途／管理主体 | 判定（v0.2） |
|---|---|---|---|
| sherpa-onnx | 16.5k / 2k | ローカルAI・公式Dart API、k2-fsa | **G6 FAIL（一次確認済み 2026-12-10）**。過去6ヶ月 human マージ 299:1、リリース human 1名（csukuangfj）、CODEOWNERS 不在。正式採用不可。PoC 比較対象は可 [S1][S20] |
| Silero VAD | 10.9k / 未確認 | VAD、MIT | G6=PASS（リリース作成者2名・主監査レポート §2 で直接確認。oss-auditor-2 の一次証跡スコープ外）、モデル重み=PASS(MIT・同)。G2(CVE)=UNKNOWN のため **ADOPT 候補（暫定）**。sherpa 経由で使う場合は sherpa 側の G6 が律速 [S2][S20] |
| Oboe | 約4.1k / 約652（第三者スナップショット） | Google、Android低遅延I/O | P1候補、P0はOS公式API（ADR-004/009）。暫定 [S3] |
| Opus | 3.4k / 848 | Xiph、音声コーデック | P1候補。暫定 [S4] |
| FLAC | 2.5k / 373（約1か月前取得） | Xiph、可逆圧縮 | P1候補。暫定 [S5] |
| RNNoise | 6k / 1.1k | Xiph、ノイズ除去 | P1、上流活動確認後。POC_ONLY（暫定） [S6] |
| SpeexDSP | 750 / 未確認 | Xiph、DSP（GitHubミラー） | **製品候補から除外（比較ベンチマーク対象のみ）**（ADR-010）。最終リリース2022年、マージ/リリース権限の分散は UNKNOWN（47:1集中、リリース実績1名）。第一候補は Pure Dart Polyphase FIR（正式採用ゲートは実機性能を含む ADR-010 G1-G6）。詳細: `docs/investigation/resampler-adoption-2026-12-10.md` [S7][S21] |
| KissFFT | 2k / 379 | FFT | 保留、属人性確認後。POC_ONLY（暫定） [S8] |
| ONNX Runtime | 22.2k / 4.4k（過去取得、別取得値に不整合あり） | Microsoft、汎用推論 | sherpaの推移依存を優先、単独追加は保留。Stars/Forks 不整合は PoC で再取得 [S9] |
| libsamplerate | 未確認 | リサンプリング | 比較ベンチマーク対象のみ。POC_ONLY（暫定） [S10] |
| miniaudio | 未確認 | 音声I/O、DSP | **REJECT（暫定）**。ハードゲート「実働メンテナー≥2」FAIL（bus factor 1、mackron 約94%） [S11][S22] |
| record | 323 / 327 | Flutter録音 | 規模基準未達、本番原則不採用 [S12] |
| Audio Kit for Dart | 1 / 1 | Dartコア・グラフ | 不採用 [S13] |
| coast_audio | 115 / 15 | Dart音声処理 | 不採用 [S14] |
| fftea | 未確認（前回調査では小規模） | Dart FFT | 原則不採用、必要時再審査 |
| audio_processing | 未確認 | Dart PCM処理 | 原則不採用 |
| WebRTC APM | 未確認 | AEC/AGC/NS | P1以降、公式上流調査。POC_ONLY（暫定） |
| pyannote.audio | 未確認 | 話者分離評価 | コード=PASS(MIT・一次確認)。モデル重み=NOT_RUN（HFゲート、一次取得不可）。**REJECT（オンデバイス非対応・設計判断）**。GPU/サーバ前提のため SDK 対象外。DER/JER サーバ側ベースライン用途のみ [S20] |
| WeSpeaker | 未確認 | 話者Embedding | 未承認。checkpoint別ライセンス: LM版（cc-by-4.0）は条件付PASS候補、Apache表示群はUNKNOWN、CNCeleb系はFAIL。詳細: `docs/investigation/speaker-embedding-2026-12-10.md` |
| whisper.cpp | 未確認 | ローカルASR | モデル重み=**PASS(MIT・一次確認済み 2026-12-10)**。G6=UNKNOWN（直近5リリースすべて `github-actions[bot]` であり human 権限者数を判定できない；ggerganov が主作者であることは公知だが、推測で権限者数2以上とはしない）。**P0/P1 REJECT（根拠は G6 のみに縮小）**、P2 は条件付き候補。GGML 変換済み重みのライセンス継承は UNKNOWN [S20] |

追加候補は探索リストであり、採用可能性を確定したものではない。公式リポジトリで確認できた情報を優先し、ミラーの古いコミットをもって開発停止とは判定しない。

**一次証跡取得の状況（2026-12-10, oss-auditor-2）:**

| 項目 | 判定 | 証跡 |
|---|---|---|
| sherpa-onnx G6（実働権限者≥2） | **FAIL（確定）** | `gh pr list` merged_by 集計 299:1、`gh api repos/.../releases` human 1名、CODEOWNERS 3パス 404 |
| whisper モデル重み LIC | **PASS（確定）** | 公式 LICENSE（MIT）＋ README "Whisper's code and model weights are released under the MIT License." |
| pyannote コード LIC | **PASS（確定）** | 公式 LICENSE（MIT, CNRS 2020） |
| pyannote モデル重み LIC | **NOT_RUN** | HF ゲートで未認証アクセスブロック |
| 他全項目 | 暫定（一次確認 NOT_RUN） | 監査レポートの留保参照 |

### 3.3 OSS採用ゲート（案）

**v0.2 での変更点:** 配点・閾値を「提案値（人間承認待ち）」と明示。ADR-003（OSSハードゲート、例外承認と代替計画）へ移管。一次証跡取得の必須化を明記。

**ハードゲート:** 商用利用・再配布条件明確、重大な未対応の既知脆弱性なし、ビルド・テスト可能、ライセンス通知とSBOM作成可能、非Archive、メンテナンス継続性が確認できること。リリース・マージ権限を持つ実働者が2名以上と合理的に確認できること（確認できない場合はunknownで正式採用停止）。OS公式APIとDart/Flutter公式SDKは別枠評価。小規模な依存は原則不採用。詳細は `docs/adr/adr-003-oss-hard-gate.md`。

**一次証跡取得の必須化（v0.2 追加）:** ハードゲートの判定は、GitHub/GitLab API による merged_by / release author 集計、公式ライセンス本文（COPYING/LICENSE）の直接取得、ガバナンス文書（CODEOWNERS/MAINTAINERS）の確認をもって行う。二次情報（検索要約・モデル生成要約）のみに基づく判定は一次証跡として扱わず、NOT_RUN とする。一次証跡未取得の OSS は P0 開始ゲート「全依存ハードゲート合格」の判定対象外（根拠: `docs/validation/security-validation-plan.md`、`openspec/changes/add-quality-benchmark-and-oss-gates.md`）。

一次審査の目安: Stars >=500、Forks >=100、累計Contributor >=20、活動履歴2年以上。推奨: Stars >=2,000、Forks >=300、実働メンテナー>=3。長期安定した規格実装や財団管理OSSは更新頻度だけでは排除しないが、例外ADR・代替計画・承認が必要。ユーザーが例外を承認していないため現時点では例外採用なし。

| 評価軸 | 配点（提案値・人間承認待ち） | 証跡 |
|---|---:|---|
| 管理体制・継続性 | 30 | MAINTAINERS/CODEOWNERS、マージ者・リリース作成者、集中率 |
| 開発活動・実績 | 15 | 90/365日履歴、リリース履歴、Issue対応 |
| セキュリティ | 15 | OpenSSF Scorecard項目、SECURITY.md、脆弱性対応 |
| テスト・品質 | 15 | CI、Fuzz、実機・数値精度テスト |
| ライセンス・供給網 | 10 | SPDX、モデルカード、SBOM、署名・再現性 |
| 利用規模 | 10 | Stars、Forks、利用実績、pub.dev統計 |
| API・移植性 | 5 | 安定性、Android/iOS ABI、代替可能性 |

合格案: 80点以上かつ全ハードゲート合格。65〜79点はPoC限定。unknownの項目は加点せず、点数を推測しない。累計Contributor≠実働Maintainer。CHAOSS Contributor Absence Factorは50%の貢献を占める最少人数を測る一指標であり、権限者数ではない [S15]。GitHub PR検索のmerged日時と、PRのmergedBy、release author、上流のガバナンス文書を確認する [S16]。権限一覧が非公開の場合は実績ベースの下限のみ記載し、不明を解消できなければ採用しない。

## 4. アーキテクチャ・Build vs Buy

**v0.2 での変更点:** ADR-009（FFI 直接使用）を反映し、「必要時FFI」から「P0 で FFI 必須」に更新。ADR-004 の改訂（接続方式の確定）と相互参照。パイプライン間インターフェース5型の Core 契約帰属を明記。

| 案 | 利点 | 欠点 | 結論 |
|---|---|---|---|
| 既存Flutter OSS直接利用 | 短工期 | 小規模OSS依存、API統一困難 | PoC限定 |
| Audio Kit等の全面Fork | 既存グラフを再利用 | 上流停止・Fork保守、Android対応不確実 | 不採用 |
| 薄い独自Dartコア＋成熟OSS | API制御、依存隔離、移植性 | FFI/OS連携の追加工数 | 推奨（条件付き） |
| 完全自作 | 依存最小 | 数値・コーデック・推論の検証負担大 | 不採用 |

依存方向:

- `schnee_audio_core`: Dart SDKのみを原則とする。PCM、型、時間軸、バッファ、実行契約。パイプライン間インターフェース型（VadSegment / ExternalSegment / AlignedSegment / OverlapInfo / ProcessingMetrics）もここに置く（v0.2 追加、根拠: `docs/design/core-contracts.md` §9）。
- `schnee_audio_dsp`: core依存。変換、解析、最適化。リサンプラーは Pure Dart Polyphase FIR を第一候補（ADR-010）。ネイティブOSSは品質・性能ゲート未達の場合の再検討対象に留める。
- `schnee_audio_ml`: core/dsp依存。ローカルVAD、Embedding、Diarization、モデル管理。sherpa等はこのパッケージ内に閉じる。公開 API は Core のインターフェース型を import して返却し、独自定義を重複させない（v0.2 追加）。
- `schnee_audio_flutter`: core依存。Android AudioRecord・iOS AVAudioEngine への接続方式は ADR-009 提案中（PCMデータ面=FFI第一候補、制御/イベント面は未確定）。MLを強制依存にしない。

依存循環を禁止し、公開APIに第三者OSSの型を露出させない。`backends/`、ネットワーク層、provider固有アダプターは作らない。各パッケージはDart workspaceで統合管理する構想。オプション機能を利用しないアプリのビルドに不要なモデルや推論ライブラリが混入しないことを検証する。

**接続方式の提案（ADR-009、v0.2 追加・2026-12-10 条件形に修正）:** P0 の PCM データ面は FFI 転送を第一候補として PoC で検証する提案であり（ADR-009 proposed・人間承認待ち）、確定ではない。根拠の再整理: strict realtime 制約は OS コールバック内の Native コードに課されるものであり、Platform Channel が論理的に満たせないという主張は正確ではない。方式間の差はドレイン経路のコピー/GC/スループットであり、実測（NOT_RUN）で決める。制御面・イベント面の方式も PoC 後に決定する。ADR-004 は ADR-009 の承認時に接続方式の範囲で改訂される予定であり、承認前は改訂されていない。

| 機能 | 方針 | P |
|---|---|---|
| PCM/AudioFrame、sample clock、所有権 | Dart自作 | P0 |
| Ring buffer、bounded queue、cancellation | Dart自作。Native callback側は別バッファ | P0 |
| RMS/Peak/dBFS、ゲイン、簡易波形 | Dart自作 | P0 |
| WAV PCM16最小subset、分割保存 | Dart自作、未知形式を明示拒否 | P0 |
| 高品質リサンプル | Pure Dart Polyphase FIR（第一候補、ADR-010ゲート）。SpeexDSP/WebRTC等は比較ベンチマーク対象のみ | P0 |
| FFT/STFT | P0必須ではない、KissFFT等PoC | P1 |
| VAD・Embedding | sherpa-onnx公式Dart API / Sileroモデル。**sherpa G6 FAIL のため P0 開始はスコープ判断待ち** | P0（条件付き・後述10） |
| 録音 | OS公式API（Android AudioRecord、iOS AVAudioEngine）。接続方式は ADR-009 提案（承認待ち） | P0（ゲート待ち） |
| PCM再生・低遅延音声 | OS API、Oboeは必要時 | P1 |
| Opus/FLAC | OS対応形式または上流ライブラリ | P1 |
| ノイズ除去/AEC/AGC | RNNoise/WebRTC APM等、入力・参照音を明示 | P1 |
| Compaction、Chunk Plan、TimeMap | Dart独自 | P0 |
| 外部結果の時刻復元・話者付きテキスト整列 | Dart独自、入力は中立型 | P0 |
| 話者ID再統合・動的クラスタリング | Dart独自、EmbeddingはOSS | P1 |
| ローカルDiarization | OSS | P1 |
| ASR/TTS・音声信号分離 | OSS、必要性・性能で別途判断 | P2 |

OS公式APIは成熟OSS評価の例外というより別のプラットフォーム依存である。録音・再生にOS固有実装が必要。Oboeは低遅延要求が確認されるまでP0では採用しない。Androidのバックグラウンド録音制限とiOSの割り込み対応は必須 [S17][S18]。

## 5. 機能要件（OpenSpec化対象）

**v0.2 での変更点:** C-01/C-02/C-03 は Core 契約 v0.2-draft で解決済み（データ契約節に反映）。UKN-05（SpeakerResult/ChunkPlan）は枠定義済み。ML-03 を P1 条件付きに明確化。

| ID | 優先 | SHALL要件と受入条件 |
|---|---|---|
| CORE-01 | P0 | PCM形式・rate・channel・sample positionを明示し、形式不一致を拒否。Int16/Float32変換の飽和・NaN検証。 |
| CORE-02 | P0 | 有界キュー、所有権、キャンセル、エラー伝播を定義。二重解放、キュー無限増加、未通知ドロップを禁止。 |
| CORE-03 | P0 | 直列処理＋分岐、形式契約、flush/reset/disposeを実装。任意DAG・循環・動的再構成は非対象。 |
| IO-01 | P0 | 権限取得済み端末からPCMを取り込み、セッション中断・デバイス変更・欠落をイベント通知。 |
| IO-02 | P0 | 連続録音をディスクへ分割保存、チェックポイントから回復。途中書込みの完全性を検証。 |
| DSP-01 | P0 | 16/24/48kHz変換、ダウンミックス、PCM変換、基本ゲイン・ピーク測定。アンチエイリアスの参照試験。 |
| DSP-02 | P0 | PCM16 WAV限定の入出力。未対応形式を構造化エラーで返す。サイズ検証・破損入力・長さオーバーフロー試験。 |
| OPT-01 | P0 | VADを利用した候補区間生成。低確度・短い相づち・重複発話の疑いがある区間は保守的に保持。 |
| OPT-02 | P0 | 非破壊の無音除去・チャンク分割。最適化音声と元のsample rangeの対応表を出力。 |
| OPT-03 | P0 | 処理時間、入力/出力byte数、保持・除外時間を計測。送信や実課金はSDKの責務外。 |
| ALIGN-01 | P0 | 外部から与えられた中立型のセグメント/単語時刻を元音声へ復元。ギャップを跨ぐ区間は分割または曖昧扱い。 |
| ALIGN-02 | P0 | 重複セグメントの整列・差分通知。元の推論結果を保持し、無根拠な文字修正は禁止。 |
| ML-01 | P0 | 外部通信なしでVADを実行。モデル未配置（`ModelNotPlacedError`）、ハッシュ不一致（`ModelDigestMismatchError`）、OOM（`ResourceExhaustedError`）を明示し録音を継続。 |
| ML-02 | P0 | Embeddingを取得。サンプルレート・モデル版・正規化を明記。短時間・雑音・同時発話では未確定扱いを許容。 |
| ML-03 | P1（条件付き） | チャンク間話者ID統合。類似度・overlap・cannot-link等を使い、曖昧時は統合せずUNKNOWN保持。**P1 条件付き（2026-12-10 判断）: P0 では統合を実行せず UNKNOWN 保持のみ（Lane 5 の P0 スコープは OPT-01/02/03 + ALIGN-01/02）。P1 で Embedding 品質の実測後に有効化。最終承認は人間。** |
| ML-04 | P1 | ローカル話者分離を提供。2/4/8/10/15/20人、同時発話を分けてDER/JERを評価。対応上限を公開。 |
| CODEC-01 | P1 | 圧縮形式の能力照会とファイル生成。利用先の受理形式はアプリが指定。 |
| ENH-01 | P1 | ノイズ除去のオン/オフ切替、原音との比較。AECは再生参照と遅延推定を必要とする。 |
| RES-01 | P0 | 低メモリ設定、並列数上限、推論停止・延期。録音を最優先にする。 |
| RES-02 | P1 | 温度・電力・端末制約に応じた制御。ホストのポリシー指定を優先。 |
| EXT-01 | P2 | ローカルASR/TTS、同時発話の信号分離、高度編集を別機能として評価。 |

### 5.1 データ契約

**v0.2 での変更点:** Core 契約 v0.2-draft rev.3（`docs/design/core-contracts.md`）に完全追従。C-01（TimeMapEntry の sample rate 区別）、C-02（AudioFrame.data.length のコンストラクタ検証）、C-03（TimeMap.entries 不変性）を解決。resamplerDelaySamples の符号規約・適用タイミング・復元規則（§3.2.1）と、パイプライン間インターフェース5型（§9）を追加。

- 時間軸: 原音のsample frame index（64bit整数）を正本とする。半開区間[start,end)、stream ID、format revisionを持つ。複数クロックの混在は禁止。リサンプル時は有理数比と丸め規則を固定（`floor(input_samples * out_rate / in_rate)`）。
- 音声データ: immutableな記述子と明示的なbuffer ownership。borrowed viewをIsolate間に無制限に渡さない。コピー数も計測。
- TimeMap: 派生区間→原音区間のpiecewise mapping、削除区間、resampler delay、gap、revision、入力digestを保持。削除した音声信号を復元できるとは主張しない。`sourceSampleRate` / `derivedSampleRate` を持ち、`entries` は不変（unmodifiable view、revision 増加時は新インスタンス）。`AudioFrame.data.length` はコンストラクタで検証し、不一致は `FormatMismatchError`。
- resamplerDelaySamples: 非負整数（負値は `FormatMismatchError`）。派生側レート基準。適用は DSP 段で一度だけ（一度だけ原則）。TimeMap エントリへの再付与と復元クエリでの再減算は禁止（二重補正防止）。復元はエントリ相対の piecewise 変換で行う。詳細は `docs/design/core-contracts.md` §3.2.1。
- パイプライン間インターフェース型（v0.2 追加）: `VadSegment`（原音クロック基準の VAD 区間）、`ExternalSegment`（外部中立セグメント、派生クロック基準）、`AlignedSegment`（原音復元済み、gapCrossed/isAmbiguous 保持）、`OverlapInfo`（同時発話の重複記録）、`ProcessingMetrics`（処理時間・byte・保持/除外時間・コピー数）。すべて Core の公開契約（`docs/design/core-contracts.md` §9）。第三者 OSS 型露出禁止ルールの対象外（SDK 独自 Dart 型）。
- SpeakerResult: session-scoped ID、区間、confidence（不明ならnull）、モデル・処理版、overlap、unknown。異モデルEmbeddingの直接比較禁止。セッション跨ぎの恒久話者識別は初期対象外。
- ChunkPlan: source span、padding/overlap、encoded format、digest、処理プロファイル。SDKは計画とファイルを返すのみ。
- APIはoffline/batchとstreamingを区別。strict realtime callbackでDartアロケーション・同期I/O・推論を行わない。

## 6. 精度・処理負荷・利用コストの最適化

**v0.2 での変更点:** 検証実験系列 B0〜B5 と測定定義は `docs/validation/benchmark-plan.md` に移管（本節は要旨のみ）。

原音保存を優先し、用途別派生音声を生成する。Diarization用とASR用で同じ無音削除・ノイズ除去を強制しない。音量の小さい話者や重複発話を失う可能性があるため、初期既定は保守的な処理とする。

| 施策 | 効果の仮説 | 検証 |
|---|---|---|
| 高確度の長い無音除外 | 外部処理対象時間削減 | 発話欠落、CER/DER、実際の課金秒数 |
| Opus/FLAC | データ量減少 | codec受理可否、話者特徴量の変化 |
| リサンプル | 入力量・ローカル計算削減 | エイリアシング、モデル要求形式 |
| 発話境界分割 | 境界の誤認識減少 | padding分の重複コストも計上 |
| Embeddingによる話者統合 | チャンク跨ぎID整合 | 誤統合率、誤分割率、DER/JER |
| 軽量な品質評価 | 不確実区間選定 | 閾値校正、誤った処理省略 |

例（単価は仮定せず割合で示す）: 原音60分から高確度無音を18分除去し、padding/重複で2分追加すると44分。音声時間課金が線形なら削減率26.7%（**提案値・未計測**）。圧縮によるbyte削減は別であり、時間課金削減とは限らない。外部サービスの最低課金、端数、対応形式、再処理に応じて実コストは変動。原音を保存した状態で、外部ASR・話者分離結果をオフラインfixtureとして受け入れテストする。話者数上限のある外部モデルに対し、チャンク間のID統合だけでは上限を超える同一区間の話者混同を解消できない。

**実験系列（詳細は `docs/validation/benchmark-plan.md`）:** B0=原音＋既存OSS直接、B1=同一OSS＋SDK、B2=リサンプル・圧縮、B3=VAD＋compaction、B4=話者ID統合、B5=負荷制御。固定fixtureを使い、変数を一つずつ追加する。

## 7. 非機能要件・受入基準

**v0.2 での変更点:** NFR-01〜11 の測定手順・判定は `docs/validation/benchmark-plan.md`、テスト設計は `docs/validation/test-strategy-and-fixtures.md` に移管。全数値目標は「提案値（人間承認待ち）」であり実測値ではないことを明記。

以下はPoCで校正する暫定目標（**全項目 提案値・人間承認待ち。実測値ではない**）。各数値は対象端末・リリースAOTビルド・モデル・入力条件を固定して比較する。

| ID | 項目 | 暫定基準（提案値） |
|---|---|---|
| NFR-01 | 録音 | 3時間連続、通常動作の欠落0、割り込み時は欠落と理由を記録 |
| NFR-02 | メモリ | SDK追加ピークRSS: basic <=32MB、AI <=150MB（プロセスbaselineとの差、OS指標を記録）。未達機能は低性能端末で無効化または延期。 |
| NFR-03 | 性能 | 基本DSP RTF <=0.1、VAD <=0.2を目標。持続処理はRTF <1。モデル別測定。 |
| NFR-04 | 応答 | UI Isolateで重い処理をしない。フレーム遅延p95と欠落をBaseline比較。 |
| NFR-05 | 品質 | TimeMapは合成fixture上で規定丸め後sample一致。外部推論時刻誤差とは別。リサンプル経路は v0.2 契約の `sourceSampleRate`/`derivedSampleRate` による手順で検証（`test-strategy-and-fixtures.md` Section 4.2）。 |
| NFR-06 | 音声最適化 | 評価セットのCER悪化<=1絶対ポイント、DER悪化<=2絶対ポイントを暫定上限。会議別集計と信頼区間を併記。 |
| NFR-07 | 費用代替指標 | 発話保持を前提に、無音の多い評価群で処理時間20%以上削減を目標。PCM16 16kHz基準の圧縮byte削減は70%以上をP1目標。 |
| NFR-08 | セキュリティ | SDK起因外部通信0件。permission拒否、悪意あるファイル、モデルdigest、ログ秘匿を検証。 |
| NFR-09 | 発熱・電力 | 30分/3時間連続テストで温度・サーマル状態・電力を測定。録音のみと比較し、閾値はPoCで確定。 |
| NFR-10 | 再利用性 | 録音アプリと音声最適化アプリの2例でcoreを再利用し、サービス固有依存なし。 |
| NFR-11 | 配布 | Android/iOSの実機ビルド、SBOM・LICENSE通知、不要ML依存なし、バイナリ増分を計測。 |

**測定の詳細（v0.2 移管先）:** レベル定義（RTF/RSS/電力/byte/処理時間の定義式）、B0〜B5 の交絡因子統制、DER/JER/CER の評価条件（collar・overlap・話者数層別・信頼区間）は `docs/validation/benchmark-plan.md`。テスト4層構造（L1〜L4）、fixture 一覧、試験データと閾値調整データの分離、PoC 合否ゲートは `docs/validation/test-strategy-and-fixtures.md`。少なくとも日本語会議（2/4/8/10/15/20人、短い相づち、遠距離・雑音・重複発話を層別化）、合成信号、音声中断fixtureを用意する。実データは利用・再配布許諾済みのものを使用。試験データと閾値調整データを分離。

## 8. 障害モード・運用・プライバシー

**v0.2 での変更点:** エラー型を Core 契約 v0.2 の分類に統一（`ModelNotPlacedError` / `ModelDigestMismatchError` / `ResourceExhaustedError` の混同禁止）。検証手順を `docs/validation/security-validation-plan.md` に移管。OSS 監査結果の暫定値扱いを明記。

| 障害 | 対策 |
|---|---|
| 録音キュー飽和 | 推論・分析を停止/延期し保存優先。録音欠落は明示イベントとgapを記録。 |
| モデル未配置 | `ModelNotPlacedError`（親: SchneeAudioError）。VAD/Embedding をスキップし録音セッションは継続。 |
| モデルdigest不一致 | `ModelDigestMismatchError`（親: DataIntegrityError）。推論を開始せずスキップ。 |
| モデルOOM・例外 | `ResourceExhaustedError`。ML worker隔離、native handle解放。無断クラウドフォールバックなし。 |
| ストレージ不足 | 事前容量確認、書込み失敗を通知、部分ファイルを保護（atomic rename）。 |
| OS割り込み・Bluetooth切断 | format revision/discontinuity、再開はOS制約とユーザー操作に従う。 |
| プロセス終了 | 完了済みチャンク、チェックポイント、atomic renameで回復。強制終了中の録音継続は保証しない。 |
| 誤った話者ID | UNKNOWN、原結果の保持、revision付き再統合、異なる話者の誤統合防止。 |
| OSS供給網 | 依存allowlist、hash、SBOM、ライセンス、CVE監視、更新時回帰テスト。 |

監視: ローカルの構造化メトリクス・trace ID・失敗コードをアプリへ提供。原音・Embedding・文字起こしを既定ログへ含めない。モデルと録音はアプリ指定の保存先・削除ポリシーに従う。SDKから外部テレメトリ送信なし。バックアップ/DRはホストアプリの責務。SDKはクラッシュ復旧可能なローカル形式と検証APIを提供。録音同意・OS権限・生体情報用途に関する法令対応はアプリの責務だがSDKは最小限データを保持する。

**OSS 監査結果の暫定値扱い（v0.2 追加）:** 本書および各設計書が引用する OSS 監査判定は、一次証跡取得完了分を除き暫定値（一次確認 NOT_RUN）であり、正式採用の根拠としては使用できない（`docs/investigation/oss-audit-dsp-system.md`, `oss-audit-ai-ml.md` の留保、`docs/validation/security-validation-plan.md` Section 2）。確定済み3項目（sherpa-onnx G6=FAIL、whisper モデル重み=PASS、pyannote コード=PASS）を除く。

## 9. 開発計画・工数

**v0.2 での変更点:** 設計フェーズ（Phase A/B/C）の実績を追記。本実装は未着手であることを明記。

1人日=8時間。既存OSSを活用しAIコーディング併用とするが、実機評価・レビューの工数を除外しない。工数は設計上の概算で実績値ではない。

| フェーズ | 成果物 | 人日（追加・提案値） | 累計 |
|---|---|---:|---:|
| PoC | OSS監査、実機ビルド、VAD/リサンプル、比較計測、ADR | 5〜8 | 5〜8 |
| P0 | Core、録音、PCM/WAV、VAD、compaction、TimeMap、Embedding、fixture、サンプル | 15〜25 | 20〜33 |
| P1 | 話者統合、Diarization、圧縮、再生、品質・負荷改善、必要に応じAEC | 25〜40 | 45〜73 |
| P2 | 高度DSP、選択的ASR/TTS・信号分離、公開安定版 | 30〜60 | 75〜133 |

週20時間ならPoC約2〜3.2週、P0累計8〜13.2週、P1累計18〜29.2週、P2累計30〜53.2週。週40時間なら半分。並列レーンは待ち時間の削減に使うが、人数・実機・レビュー制約があるため工数を単純に1/6しない。主要コスト因子は開発時間、iOS/Android実機検証、CIのmacOS時間、依存更新、検証音声の整備。SDKに推論API費用は発生しない（外部検証費用は別途）。

**設計フェーズの実績（v0.2 追加）:** 2026-12-10 に6レーン並列（Core / DSP / Mobile / ML / Pipeline / OSS監査・検証）で追加調査・要件整理・技術選定・詳細設計・OpenSpec・ADR の作成を実施し、独立レビューエージェントによる相互レビュー（指摘1〜8）と修正を完了した。成果物は `docs/design/`（core-contracts, dsp-pipeline, mobile-audio-io, local-ml-pipeline, pipeline-and-timemap）、`docs/investigation/`（OSS監査2本）、`docs/validation/`（検証計画3本）、`docs/adr/`（ADR-001〜009）、`openspec/`（6 changes）。**本実装（packages/ 以下）は未着手。** 設計フェーズの精確な人日実績は計測していないため [UNKNOWN]。

### レーン分割

| Lane | 担当 | 依存 |
|---|---|---|
| 1 | Core、データ契約、公開API | 最初に契約凍結（v0.2-draft rev.3 確定済み） |
| 2 | DSP・リサンプル・WAV | Core契約 |
| 3 | Android/iOS録音・セッション・復旧 | Core契約（FFI 直接使用・ADR-009） |
| 4 | ローカルVAD/Embedding・モデル管理 | Core契約、OSS承認 |
| 5 | Compaction/TimeMap/Alignment/話者統合 | Lane 1/2/4 |
| 6 | OSS調査、ライセンス、CI、精度・性能テスト | 初期から横断 |

OpenSpec変更案は `define-audio-core-contracts`（accepted・v0.2）, `add-mobile-capture`, `add-dsp-and-wav`, `add-local-vad-and-embedding`, `add-audio-compaction-and-timeline`, `add-quality-benchmark-and-oss-gates` に分離する（`openspec/INDEX.md`）。仕様は日本語を基本とし、要件ID、受入シナリオ、変更依存、非対象を明記。PRはレーンごとに分割し、独立Reviewerを配置。契約テスト、静的解析、ライセンス検証、実機試験を通過したもののみ統合。

## 10. PoC実施・決裁ゲート

**v0.2 での変更点:** P0開始判定に「AI/ML依存の G6 解消または P0 スコープ縮小」を追加。一次証跡取得の必須化を反映。

1. 主要OSSごとに90/365日の人間によるコミット・PRマージ者・リリース作成者の下限、Contributor Absence Factor、ガバナンス、セキュリティポリシー、上流URLを証跡付きで記録。ハードゲート未達は採用しない。**判定は GitHub/GitLab API 等の一次証跡で行い、二次情報のみで判定しない（v0.2 追加）。**
2. Android/iOSの最小サンプルを作り、実機で録音、PCM、リサンプル、VAD、Embeddingを動かす。公式Dartバインディングがあるsherpaを優先し、独自FFIは不足分に限定する。**sherpa-onnx は G6 FAIL のため、P0 スコープ判断（後述5）が済むまで依存追加を行わない。**
3. 音声前処理なし/ありで同じ評価セットを処理し、音質・時刻復元・発話保持・処理秒数・byte・RTF・RSSを測定する。
4. 公式OSSと薄い独自コアのオーバーヘッドを比較し、単純な関数群で足りる場合はパイプライン抽象化を縮小する。基本機能で合格しなければNative最適化より先にスコープと設計を再検討する。
5. P0開始判定: (a) 採用する全依存がハードゲート合格、**かつ (b) AI/ML依存について G6 解消が確認できるか、または P0 スコープから VAD/Embedding を除外する縮小スコープが承認されているか（v0.2 追加）、** かつ (c) Android/iOS実機ビルド成功、録音の欠落・時刻変換試験成功、VAD性能が暫定基準を満たすこと（この項は ML を含むスコープにのみ適用する。ML を除外した縮小スコープでは VAD 性能の項を外す）。未達はNO-GOまたは縮小スコープの再承認。P1/P2はP0の実測結果で別途工数再計算する。

**現状の P0 開始判定（2026-12-10）:** (a) 未達（正式採用可能な AI/ML 依存ゼロ）、(b) sherpa-onnx G6=FAIL 確定のため縮小スコープ承認が必要、(c) 未実施（本実装未着手）。→ **現状は NO-GO。** 人間によるスコープ判断（後述 12「人間承認待ち事項」）が P0 開始の前提。

**NO-GO 解消条件（3分岐・v0.2 追加）:** (i) G6 準拠の ML 依存への差し替え（sherpa-onnx 以外の候補を採用）、(ii) P0 スコープからの ML 依存除外（VAD/Embedding なしで Core/DSP/IO のみ着手）、(iii) 人間による例外承認 ADR（ADR-003 の手続き、代替計画とセット）。いずれも人間承認必須。

**レーン別ゲートへの読み替え（2026-12-10 追補）:** 上記の NO-GO は ML を含むスコープへの判定であり、P0 全体の着手を一律に止めるものではない。各レーンは依存関係の辺ごとにゲートを判定する（詳細: `docs/design/lane-gates.md`）。Core / DSP Pure Dart / Pipeline Pure Dart / Quality は GO、Mobile・ML は個別ゲート（ADR-009 承認・OSS 一次証跡）未達のため BLOCKED である。リサンプラーは Pure Dart を第一候補とし、SpeexDSP は製品候補から除外（ADR-010）。

## 11. ADR

**v0.2 での変更点:** ADR-009 を追加。ADR-004 の改訂（ADR-009 との相互参照）を明記。ADR-005 は起草完了（proposed）。

- ADR-001: On-device only / No network. — `docs/adr/adr-001-on-device-no-network.md`
- ADR-002: Dart Firstと薄い独自Core、第三者型の非公開化。 — `docs/adr/adr-002-dart-first-thin-core.md`
- ADR-003: OSSハードゲート、例外承認と代替計画。 — `docs/adr/adr-003-oss-hard-gate.md`（閾値は提案値・人間承認待ち）
- ADR-004: OS公式録音API優先、低遅延時のみOboe等。 — `docs/adr/adr-004-os-native-audio-first.md`（接続方式は ADR-009 承認時に改訂予定。承認前は未改訂）
- ADR-005: PCM・sample clock・TimeMapのデータ契約。 — `docs/adr/adr-005-data-contract.md`（**proposed・v0.2 反映済み**）
- ADR-006: 原音優先・非破壊派生処理・未知話者の扱い。 — `docs/adr/adr-006-source-audio-first-non-destructive.md`
- ADR-007: ML依存分離・モデルのオフライン供給。 — `docs/adr/adr-007-ml-dependency-isolation-offline-models.md`（正式採用 AI/ML 依存ゼロ）
- ADR-008: 低スペック端末の資源制御、録音優先。 — `docs/adr/adr-008-low-spec-resource-control.md`
- ADR-009: P0 における Android/iOS 音声 I/O の FFI 直接使用。 — `docs/adr/adr-009-ffi-direct-usage.md`（**v0.2 追加・proposed・人間承認待ち**）

## 12. 未解決事項・人間承認待ち・反証条件

**v0.2 での変更点:** C-01〜C-05 のステータス更新。人間承認待ち事項の一覧を追加。sherpa-onnx G6 解消計画を明記。

### 12.1 Core 契約の未解決事項（C-01〜C-05）

| ID | 事項 | ステータス |
|---|---|---|
| C-01 | TimeMapEntry の sample rate 区別 | **解決済み（v0.2-draft）** — `sourceSampleRate`/`derivedSampleRate` 追加。実装完了後に最終検証 |
| C-02 | AudioFrame.data.length の強制 | **解決済み（v0.2-draft）** — コンストラクタ検証 + `FormatMismatchError` |
| C-03 | TimeMap.entries の不変性 | **解決済み（v0.2-draft）** — unmodifiable view、revision 増加時は新インスタンス |
| C-04 | strict realtime path の静的解析ルール | **[UNKNOWN]** — UKN-01: custom lint / analyzer plugin 検討中。PoC で選定 |
| C-05 | Isolate転送形式未比較 | **[UNKNOWN]** — UKN-03: `TransferableTypedData` vs `SendPort` の性能比較。PoC で実施 |

### 12.2 人間承認待ち事項（v0.2 追加）

以下は CLAUDE.md 安全規則に該当し、本提案書では承認していない。

1. **P0 スコープの ML-03 扱い:** P1 条件付き（P0 は UNKNOWN 保持のみ）とする判断は済んでいるが、最終承認が必要。
2. **AI/ML 依存の P0 開始判断:** sherpa-onnx G6=FAIL 確定のため、(a) P0 スコープから VAD/Embedding を除外する縮小スコープ、(b) 権限分散実現までの延期、(c) 人間による例外承認 ADR（ADR-003 所定）のいずれかの選択。
3. **sherpa-onnx の正式採用判断:** G6 FAIL のため現状不可。新規メンテナーの権限昇格実証または例外 ADR（提案書 3.3 / ADR-003）の承認が必要。例外採用は現時点で未承認。
4. **モデルライセンスの法務判断:** whisper モデル重みは MIT 一次確認済みだが、GGML 変換済み重みのライセンス継承は [UNKNOWN]。pyannote モデル重みは HF ゲートで NOT_RUN。技術監査の範囲外。
5. **OSS 監査の暫定判定の正式化:** 一次証跡取得完了後（残り項目）の正式採用判断。
6. **実機確保:** 検証用端末（最低性能 4コア/3GB Android 実機を含む）の機種・OS・台数と iOS 署名環境。
7. **評価用音声データの調達と再配布許諾:** 日本語会議 fixture（2〜20人層別）の許諾済みデータ確保。
8. **macOS CI ランナーの利用可否:** コスト発生のため承認必須。
9. **検証用の外部 ASR/話者分離 API 利用:** SDK 外・検証用途のみ。費用と外部送信が発生するため承認必須（SDK 本体の外部通信禁止とは別）。
10. **ADR-009（FFI 直接使用）の承認:** proposed。Native ビルドパイプライン必須化の影響確認。
11. **採用ゲートの配点・閾値:** Section 3.3 の配点表は提案値（人間承認待ち）。
12. **P0 スコープ・機能範囲・暫定OS下限・閾値・ライセンス候補・工数:** 提案者の判断であり、ユーザーの最終承認事項（v0.1 から継続）。

### 12.3 その他の未解決事項・反証条件

- ONNX RuntimeのStars/Forksは取得結果に不整合があった。人気規模は参考値にとどめ、PoCで公式APIから再取得する。
- モデル重み（whisper 以外）、コーデックのビルドオプション、ライセンス互換性、最小OS、Android ABI、iOS配布条件、実機でのバイナリサイズは未検証。
- 3GB端末でP0目標に達しない場合はVAD/Embeddingの実行頻度、モデル、処理時期を変更し、必要ならEmbeddingをP1へ延期する。
- 既存の成熟したOSSがコア要件・ガバナンス基準を満たすと確認できれば、独自コアの該当部分を縮小する。逆に、成熟OSSであっても管理体制不明なら採用しない。
- 設計書の [UNKNOWN] / NOT_RUN 項目（UKN-01〜14、MOB-UKN-01〜10、ML-UKN-01〜14、PIPE 未確定 14件等）は PoC で解消する。一覧は各設計書の未確定事項節を参照。
- 実機で確認していない性能・音質・欠落0を主張しない（CLAUDE.md 安全規則）。

## 13. 一次情報・調査出典

**v0.2 での変更点:** 設計・監査・検証・ADR 各文書への出典パスを追加（[S20]〜[S22]）。

### v0.1 由来（[S1]〜[S19]）

[S1] sherpa-onnx: https://github.com/k2-fsa/sherpa-onnx / https://github.com/k2-fsa/sherpa-onnx/releases / https://pub.dev/documentation/sherpa_onnx/latest/index.html

[S2] Silero VAD: https://github.com/snakers4/silero-vad

[S3] Oboe: https://github.com/google/oboe / https://github.com/google/oboe/releases （規模補助: https://githot.net/projects/google/oboe）

[S4] Opus: https://github.com/xiph/opus

[S5] FLAC: https://github.com/xiph/flac

[S6] RNNoise: https://github.com/xiph/rnnoise

[S7] SpeexDSP: https://github.com/xiph/speexdsp / https://gitlab.xiph.org/xiph/speexdsp （GitLab本文未取得）

[S8] KissFFT: https://github.com/mborgerding/kissfft

[S9] ONNX Runtime: https://github.com/microsoft/onnxruntime / https://github.com/microsoft/onnxruntime/releases

[S10] libsamplerate: https://github.com/libsndfile/libsamplerate

[S11] miniaudio: https://github.com/mackron/miniaudio

[S12] record: https://github.com/llfbandit/record

[S13] Audio Kit for Dart: https://github.com/btwld/audio-kit-dart

[S14] coast_audio: https://github.com/SKKbySSK/coast_audio

[S15] CHAOSS: https://www.chaoss.community/kb/metric-contributor-absence-factor/ / https://www.chaoss.community/kb/metrics-model-starter-project-health/

[S16] GitHub PR検索: https://docs.github.com/en/search-github/searching-on-github/searching-issues-and-pull-requests / OpenSSF: https://github.com/ossf/scorecard

[S17] Android AudioRecord: https://developer.android.com/reference/android/media/AudioRecord / FGS: https://developer.android.com/develop/background-work/services/fgs/service-types

[S18] Apple AVAudioSession: https://developer.apple.com/documentation/avfaudio/avaudiosession / https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions

[S19] Flutter FFIgen: https://docs.flutter.dev/interop/ffigen

### v0.2 追加

[S20] OSS監査（一次証跡取得含む）: `docs/investigation/oss-audit-ai-ml.md` / `docs/investigation/oss-audit-dsp-system.md`（一次証跡: GitHub API merged_by 集計、公式 LICENSE/README 本文、CODEOWNERS 404 確認。2026-12-10）

[S21] SpeexDSP 上流（Xiph GitLab）: `docs/investigation/oss-audit-dsp-system.md` Section 4（tmatth 等の活動確認）

[S22] miniaudio 判定: `docs/investigation/oss-audit-dsp-system.md` Section 2.8（REJECT・bus factor 1）

### 設計・検証・ADR 文書（v0.2）

- Core 契約: `docs/design/core-contracts.md`（v0.2-draft rev.3）
- DSP 設計: `docs/design/dsp-pipeline.md`
- 録音 I/O 設計: `docs/design/mobile-audio-io.md`
- ローカル ML 設計: `docs/design/local-ml-pipeline.md`
- Compaction / TimeMap 設計: `docs/design/pipeline-and-timemap.md`
- ベンチマーク計画: `docs/validation/benchmark-plan.md`
- セキュリティ検証計画: `docs/validation/security-validation-plan.md`
- テスト戦略: `docs/validation/test-strategy-and-fixtures.md`
- ADR: `docs/adr/adr-001` 〜 `adr-009`
- OpenSpec: `openspec/INDEX.md`
