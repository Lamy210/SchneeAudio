# CLAUDE.md

このファイルは Claude Code が SchneeAudio リポジトリで作業するときのガイドです。

## 現在の状態

- 実装パッケージ `schnee_audio_core`（Lane 1 契約＋Lane 5 Pure Dart）と `schnee_audio_dsp`（Lane 2 Pure Dart 部分）が存在する。`schnee_audio_ml` は契約のみ先行作成（インターフェース+manifest、推論実装なし）。`schnee_audio_flutter` は **planned（未作成）**。
- 提案書の正本候補は `docs/technical-proposal-v0.2.md`（PR #1 / `docs/technical-proposal-v0.1` ブランチ。v0.1 は履歴として残置）。いずれも **Draft / PoC 承認用**であり、承認済み実装仕様ではない。
- ゲートはレーン別に定義する（`docs/design/lane-gates.md`）。P0 全体を一律 NO-GO としない。ML/Speex FFI/Mobile は個別ゲート未達のため BLOCKED。
- 存在しないパッケージ・コマンド・モデルを前提にしない。作業前に実際のツリーと `pubspec.yaml` を確認する。

## プロジェクト概要

SchneeAudio は Android / iOS 向けのオンデバイス音声処理 SDK（Dart First）。

- 録音・PCM 変換・音響解析・音声 AI の前後処理を端末内で共通化する。
- クラウド API、バックエンド、通信、認証、課金は **対象外**。
- 利用アプリが、SDK の返す派生音声・区間マップ・品質指標を任意の処理先へ渡す。
- 推奨構成は「薄い Pure Dart コア + 成熟した OSS / OS 公式 API」。小規模な Dart ラッパーへの依存は避ける。
- SDK から外部通信をしない。テレメトリ・モデル自動ダウンロードも禁止。

### 想定パッケージ構成（実装時に確定）

| パッケージ | 責務 | 依存 |
|---|---|---|
| `schnee_audio_core` | PCM・型・時間軸・バッファ・実行契約・公開 API | Dart SDK のみ |
| `schnee_audio_dsp` | 変換・解析・最適化（リサンプル、WAV、ゲイン、FFT 等） | core |
| `schnee_audio_ml` | ローカル VAD・Embedding・Diarization・モデル管理 | core / dsp |
| `schnee_audio_flutter` | Android/iOS 録音・再生・セッション・復旧 | core |

上表のうち `schnee_audio_ml` は契約先行作成済み（実装はplanned）、`schnee_audio_flutter` は planned（未作成）。Lane 5 の Pure Dart ロジック（compaction/TimeMap/alignment）は `schnee_audio_core` 内の `lib/src/compaction/`、`timeline/`、`alignment/` に置く（pipeline-dev の担当範囲）。

- 依存循環を禁止する。
- 公開 API に第三者 OSS の型を露出させない。
- `backends/`、ネットワーク層、provider 固有アダプターを作らない。

## データ契約（変更時は特に注意）

- 時間軸の正本は **原音の sample frame index（64bit 整数）**。区間は半開区間 `[start, end)`。
- `stream ID` と `format revision` を必ず持つ。異なるクロックを暗黙に混在させない。
- リサンプルは有理数比と丸め規則を固定し、テストで一致を確認する。
- `TimeMap` は派生区間→原音区間の piecewise mapping。削除区間・resampler delay・gap・revision・入力 digest を保持する。
- 削除した音声を復元できるとは主張しない。
- 音声データは immutable な記述子 + 明示的な buffer ownership。borrowed view を Isolate 間に無制限に渡さない。
- strict realtime callback で Dart アロケーション・同期 I/O・推論を行わない。
- 未対応形式・形式不一致は暗黙変換せず、構造化エラーで拒否する。

## 機能スコープ（P0 の要約）

- Core: PCM/AudioFrame、sample clock、有界キュー、所有権、キャンセル、直列処理グラフ。
- IO: OS 公式 API による録音、連続録音の分割保存、中断・デバイス変更・欠落のイベント通知。
- DSP: 16/24/48kHz 変換、ダウンミックス、PCM 変換、ゲイン・ピーク、PCM16 WAV の限定入出力。
- Optimization: VAD 候補区間、非破壊の無音除去・チャンク分割、TimeMap 出力、処理時間・byte 数の計測。
- Alignment: 外部の中立型セグメント/単語時刻を原音へ復元。重複・gap を明示。
- ML: オフライン VAD、Embedding、P1 で話者統合・Diarization。
- 対象外: 外部通信、認証、課金、独自モデル学習、独自推論ランタイム、DAW 級編集、ハードリアルタイム DSP、完全オフライン ASR/TTS（P0）。

## 開発コマンド

パッケージ scaffold 後に `pubspec.yaml` / `melos` / Dart workspace の実態を確認してから使う。
現時点の標準候補:

```bash
dart pub get
dart analyze
dart format --output=none --set-exit-if-changed .
dart test
flutter analyze
flutter test
```

実機・iOS/Android ビルドが必要な変更では、実行した端末・OS・ビルド種別を証跡に残す。
未実行の確認を PASS と書かない。

## エージェントチーム

エージェントチームは `.claude/settings.json` の `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1` で有効。
定義は `.claude/agents/`、並列作業の入口は `/audio-team`。
チーム形成は対話セッションでのみ行われ、`claude -p` では名前付きでも通常のサブエージェントになる。

| 役割 | 種別 | 担当範囲 |
|---|---|---|
| `manager` | 進行 | タスク分解、タスクパケット、担当割当。実装しない |
| `core-dev` | 実装 | `packages/schnee_audio_core/` の契約・型・バッファ |
| `dsp-dev` | 実装 | `packages/schnee_audio_dsp/` の変換・WAV・解析 |
| `mobile-dev` | 実装 | `packages/schnee_audio_flutter/` の Android/iOS 連携 |
| `ml-dev` | 実装 | `packages/schnee_audio_ml/` の VAD・Embedding・モデル管理 |
| `pipeline-dev` | 実装 | compaction / TimeMap / alignment / 話者統合 |
| `audio-reviewer` | レビュー | 契約・時刻計算・失敗パス・プライバシー・証跡の妥当性 |
| `oss-auditor` | 調査 | OSS ハードゲート、ライセンス、SBOM、保守性、CVE |
| `test-verifier` | 検証 | analyze / format / test / build の実行と報告 |

### チームルール

1. 同一ファイルを 2 エージェントに編集させない。範囲はディレクトリ単位で分ける。
2. 並列起動は 2〜4 エージェントまで。それ以上は調整コストとトークンが増える。
3. エージェントは commit / push / branch 変更をしない。統合と最終判断はリードが行う。
4. 公開契約の変更は `core-dev` が行う。他エージェントは要求を報告し、勝手に契約を変えない。
5. 証跡の語彙は `PASS` / `FAIL` / `BLOCKED` / `NOT_RUN` / `UNKNOWN` のみ。未実行を PASS にしない。
6. 未承認の OSS・モデル・依存を追加しない。`oss-auditor` のハードゲート通過が前提。
7. SDK にネットワーク処理を追加しない。テストで外部通信 0 件を確認する。
8. 実機で確認していない性能・音質・欠落 0 を主張しない。

## CCR / Nexum 経由で使う

- `.claude/settings.local.json` は **マシン固有・git 管理外**。CCR Gateway（`127.0.0.1:3456`）経由で Nexum に接続する。
- メインは `Nexum/qwen-4-max-thinking`、サブエージェント/チームメイトは `Nexum/qwen-4-max`。
- 起動前に Gateway を立ち上げる。

```bash
ccr ui                 # 管理画面
ccr start --no-open    # バックグラウンド起動
ccr nexum-code         # 通常開発
ccr nexum-thinking     # 深い推論
ccr nexum-max          # 設計・高品質
ccr nexum-mimo         # 軽量・並列
```

- CCR が停止していると `claude` は接続できない。`curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:3456/health` で確認する。
- モデル名は CCR の Provider 登録名に合わせる。未登録名はフォールバックへ置換されることがあるため、応答の `model` を確認する。
- 詳細は [`docs/claude-code-setup.md`](docs/claude-code-setup.md) を参照。

## オートコンパクト

- `autoCompactEnabled: true`、既定 `autoCompactWindow: 200000`（mimo / deepseek は 170000）。
- `PreCompact` / `PostCompact` / `SessionStart(compact)` で `~/.claude/hooks/compact_checkpoint.py` を実行し、`~/.claude/checkpoints/<repo>/<session_id>/` に作業状態を退避する。
- checkpoint には secret・env dump・full diff を保存しない。リポジトリにもコミットしない。
- 長い設計作業はレーン単位で区切る。compact 後に前提が失われやすいので、判断理由は `docs/` か PR 本文へ残す。
- 手動で圧縮する場合は `/compact`。モデルを切り替えた直後は `/status` で実モデルを確認する。

## 安全規則

- 本番相当の秘密情報・実顧客音声・未許諾の音声データをコミットしない。
- 実機なしの性能値、OSS のメンテナー数、ライセンス条件を推測で確定しない。`UNKNOWN` と書く。
- 破壊的変更、依存追加、ライセンス判断、実課金・外部送信に関わる変更は人間の承認を要求する。
- 既存の無関係な変更を削除・上書きしない。
