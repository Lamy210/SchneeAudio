---
name: audio-team
description: SchneeAudio のエージェントチームを編成し、レーン単位の並列実装・レビュー・検証を回す。複数パッケージにまたがる変更や、実装＋監査を同時に進めたいときに使う。
allowed-tools: Agent, Read, Grep, Glob, Bash
---

SchneeAudio の開発チームを編成する。

## 使う場面

- 変更が複数パッケージ（core / dsp / ml / flutter）にまたがる。
- 実装と OSS 監査、実装とレビューを並行したい。
- ファイル集合が重複せず、並列化の効果が見込める。

使わない場面:

- 1 ファイル・1 パッケージの小さな修正（リードが直接行う）。
- 調査だけ（`oss-auditor` を単独で使う）。
- 検証だけ（`test-verifier` を単独で使う）。

## チーム

| 役割 | 種別 | 担当範囲 |
|---|---|---|
| `manager` | 進行 | タスク分解、タスクパケット、割当 |
| `core-dev` | 実装 | `packages/schnee_audio_core/` |
| `dsp-dev` | 実装 | `packages/schnee_audio_dsp/` |
| `mobile-dev` | 実装 | `packages/schnee_audio_flutter/` |
| `ml-dev` | 実装 | `packages/schnee_audio_ml/` |
| `pipeline-dev` | 実装 | compaction / TimeMap / alignment |
| `audio-reviewer` | レビュー | 契約・失敗パス・プライバシー・証跡 |
| `oss-auditor` | 調査 | OSS・ライセンス・SBOM・CVE |
| `test-verifier` | 検証 | analyze / format / test / build |

## ワークフロー

1. **分解**
   - `CLAUDE.md` と対象タスク、`docs/technical-proposal-v0.1.md` を読む。
   - レーン単位に分割し、各タスクのファイル集合が重複しないことを確認する。
   - 公開契約の変更、横断ユーティリティ、依存追加はリードが持つ。
   - `manager` にタスクパケットを作らせてもよい。

2. **並列起動**
   - Agent ツールで `subagent_type` に役割名を指定する。
   - **エージェントチームとして動かす場合は `name` も付ける**（例: `name: "core-1"`）。`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1` の対話セッションでは、名前付きの Agent 呼び出しがチームメイトになる。
   - `claude -p` などの非対話モードではチームは形成されず、名前付きでも通常のサブエージェントとして動く。チームの動作確認は対話セッションで行う。
   - 2〜4 エージェントまで。各プロンプトに次を含める:
     - 対象ファイル（絶対パスまたはリポジトリ相対）
     - 受入条件と対象外
     - 検証コマンド
     - 境界を越える変更は編集せず報告する指示
     - 証跡の語彙（`PASS` / `FAIL` / `NOT_RUN` / `BLOCKED` / `UNKNOWN`）

3. **統合**
   - 境界跨ぎの契約・共有型・依存をリードが統合する。
   - エージェント間で同じファイルを編集させない。
   - 競合したら片方を止め、契約側の判断を先に確定する。

4. **検証**
   - `test-verifier` で analyze / format / test を実行する。
   - 実機ビルドが必要なら、端末・OS・ビルド種別を記録する。
   - 未実行は `NOT_RUN`。

5. **レビュー**
   - `audio-reviewer` で契約・時刻・失敗パス・プライバシーを確認する。
   - OSS・モデル・依存を追加したら `oss-auditor` を通す。
   - `MERGE_BLOCKED` の場合はマージしない。

6. **報告**
   - 変更内容、各エージェントの担当、検証結果、未実行・不明・承認待ちを列挙する。

## ルール

- 同一ファイルを 2 エージェントに編集させない。
- エージェントは commit / push / branch 変更をしない。
- 未承認の OSS・モデル・依存を追加しない。
- SDK に外部通信を追加しない。
- 実機で確認していない性能・音質・欠落 0 を断定しない。
- 提案書 v0.1 は Draft。承認済み仕様として扱わない。
