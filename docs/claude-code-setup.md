# Claude Code セットアップ（エージェントチーム + CCR + オートコンパクト）

SchneeAudio を Claude Code で開発するための設定手順。`SchneeDesignSystem` / `SchneeAd` / `schneeplane` / `dev-page-toolkit-chrome` の設定を参考にしている。

## 1. 何が入っているか

| パス | 役割 | Git |
|---|---|---|
| `.claude/settings.json` | 共有設定。エージェントチーム有効化、`teammateMode`、権限 | 管理する |
| `.claude/settings.local.json` | マシン固有。CCR/Nexum 接続、モデル、オートコンパクト、hooks | 管理外（`.gitignore`） |
| `.claude/agents/*.md` | エージェント定義（実装 5、レビュー/監査/検証 3、進行 1） | 管理する |
| `.claude/commands/audio-team.md` | `/audio-team` のチーム編成コマンド | 管理する |
| `.claude/skills/schnee-audio/SKILL.md` | 音声 SDK の不変条件・検証手順 | 管理する |
| `CLAUDE.md` | リポジトリ全体の作業ガイド | 管理する |
| `docs/claude-code-setup.md` | 本ドキュメント | 管理する |

## 2. 前提

- macOS / Linux
- Node.js 22 以上、Claude Code インストール済み
- CCR（Claude Code Router）と Nexum Router の Provider 登録済み
- Dart / Flutter SDK（実装開始後）
- CCR Gateway が `127.0.0.1:3456` で起動していること

```bash
node --version
claude --version
ccr --help
```

## 3. CCR / Nexum の起動

```bash
ccr ui                 # 管理画面（ローカル）
ccr start --no-open    # バックグラウンド起動
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:3456/health
```

`200` 以外なら Gateway が落ちている。CCR の Provider に次のモデルが登録されていることを確認する。

```text
qwen-4-max
qwen-4-max-thinking
qwen-3.8-max-thinking
qwen-3.7-max
xiaomi-mimo-2.6
```

未登録モデルを指定すると、エラーではなくフォールバックへ置き換わることがある。応答の `model` と `/status` で実モデルを確認する。

## 4. 起動方法

### リポジトリの設定で素の `claude` を使う

`.claude/settings.local.json` が CCR を指すため、このリポジトリではそのまま使える。

```bash
cd /Users/lamy210/dev/github/SchneeAudio
claude
```

### CCR プロファイルで起動する

どのリポジトリでも同じモデル構成を使いたい場合:

```bash
ccr nexum-code       # Nexum/qwen-4-max
ccr nexum-thinking   # Nexum/qwen-4-max-thinking
ccr nexum-max        # Nexum/qwen-4-max-thinking（設計向け）
ccr nexum-mimo       # Nexum/xiaomi-mimo-2.6（軽量・並列）
```

プロファイル起動でもプロジェクトの `.claude/settings.json`（エージェントチーム・権限）は適用される。

## 5. モデルの割り当て

`settings.local.json` の設定:

| 用途 | モデル |
|---|---|
| メイン（既定） | `Nexum/qwen-4-max-thinking` |
| Opus / Sonnet 相当 | `Nexum/qwen-4-max-thinking` |
| Haiku / 軽量 | `Nexum/qwen-3.7-max` |
| サブエージェント / チームメイト | `Nexum/qwen-4-max` |

エージェントチームではメインが思考モデル、各チームメイトが `qwen-4-max` で動く。重い設計はメイン、並列実装はチームメイトに寄せる。

一時的に変える場合:

```bash
claude --model Nexum/qwen-4-max
```

セッション中は `/model`、実モデルの確認は `/status`。

## 6. マシン固有設定の再作成

`.claude/settings.local.json` は Git 管理外。別マシンでは次の点を自分の環境に合わせる。

- `apiKeyHelper`: `~/.claude-code-router/bin/ccr-claude-code-api-key-<profile>` の実パス
- `ANTHROPIC_BASE_URL` / `CLAUDE_AGENT_API_BASE_URL`: CCR Gateway の URL
- モデル名: CCR の Provider 登録名
- `hooks`: `~/.claude/hooks/compact_checkpoint.py` が存在すること

```bash
ls ~/.claude/hooks/compact_checkpoint.py
ls ~/.claude-code-router/bin/ | grep api-key
```

`apiKeyHelper` のパスが違うと `claude` が認証できない。プロファイル名を変えたら `...-api-key-<profile>` も変える。

## 7. エージェントチーム

`.claude/settings.json`:

```json
{
  "env": {
    "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"
  },
  "teammateMode": "auto"
}
```

### ロスター

| 役割 | 種別 | 担当 |
|---|---|---|
| `manager` | 進行 | タスク分解、タスクパケット、割当 |
| `core-dev` | 実装 | `packages/schnee_audio_core/` |
| `dsp-dev` | 実装 | `packages/schnee_audio_dsp/` |
| `mobile-dev` | 実装 | `packages/schnee_audio_flutter/` |
| `ml-dev` | 実装 | `packages/schnee_audio_ml/` |
| `pipeline-dev` | 実装 | compaction / TimeMap / alignment |
| `audio-reviewer` | レビュー | 契約・時刻・失敗パス・プライバシー・証跡 |
| `oss-auditor` | 調査 | OSS・ライセンス・SBOM・CVE |
| `test-verifier` | 検証 | analyze / format / test / build |

### 使い方

```text
/audio-team core の AudioFrame と ring buffer を実装して。
レビューは audio-reviewer、検証は test-verifier で。
```

または Agent ツールで `subagent_type` に役割名を指定する。

### チームとサブエージェントの違い

- **サブエージェント**: 結果を呼び出し元に返すだけ。`claude -p` でも動く。
- **エージェントチーム**: 共有タスクリストとメッセージで協調する。**対話セッションでのみ**形成される。
- チームにするには、Agent 呼び出しに `name` を付ける（例: `name: "core-1"`）。名前付きサブエージェントは、チーム有効時の対話セッションでチームメイトとして起動する。
- `teammateMode: "auto"` では、tmux / iTerm2 内なら分割ペイン、それ以外は in-process で動く。
- 1 セッション 1 チーム。チームメイトはさらにチームを作れない。

### ルール

- 同一ファイルを 2 エージェントに編集させない。
- 並列は 2〜4 エージェントまで。
- エージェントは commit / push / branch 変更をしない。
- 公開契約の変更は `core-dev` に一本化する。
- 未承認の OSS・モデル・依存を追加しない。
- 実機で確認していない性能・音質を PASS にしない。

## 8. オートコンパクト

`settings.local.json` で有効化している。

```json
{
  "autoCompactEnabled": true,
  "autoCompactWindow": 200000,
  "modelSettings": {
    "Nexum/qwen-4-max-thinking": { "autoCompactWindow": 200000 },
    "Nexum/xiaomi-mimo-2.6": { "autoCompactWindow": 170000 }
  }
}
```

- 既定は 200k。mimo / deepseek 系は 170k。
- 実際に auto-compact が発動する effective window は、設定値から約 20k を引いた値（実測: 200k → 180k、170k → 150k）。
- モデルごとに `modelSettings` で上書きできる。
- 手動で圧縮する場合は `/compact`。

### checkpoint hooks

`PreCompact` / `PostCompact` / `SessionStart(compact)` で `~/.claude/hooks/compact_checkpoint.py` を実行する。

| タイミング | 動作 |
|---|---|
| PreCompact | 作業状態を退避し、圧縮用の要約ガイドを出す |
| PostCompact | 生成された要約を保存する |
| SessionStart(compact) | 直近 checkpoint をコンテキストへ戻す |

保存先: `~/.claude/checkpoints/<repo>/<session_id>/`

- secret、env dump、full diff は保存されない。
- リポジトリにはコミットしない（`.claude/checkpoints/` は Git 管理外）。
- hook が無い環境では、この 3 つの hooks を削除するか `compact_checkpoint.py` を配置する。

### 運用

- 長い設計はレーン単位で区切る。compact 後は前提が薄れるため、判断理由を `docs/` か PR 本文に残す。
- 大規模な調査結果はファイルに書いてから要約する。
- compact 直後は `/status` でモデルとコンテキストを確認する。

## 9. 動作確認

```bash
# Gateway
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:3456/health

# Claude Code（単発）
cd /Users/lamy210/dev/github/SchneeAudio
claude -p "Reply with exactly: OK" --max-turns 1

# CCR プロファイル
ccr nexum-code -- -p "Reply with exactly: OK" --max-turns 1
```

`OK` が返れば接続は成功。

## 10. トラブルシューティング

### `claude` が接続できない

```bash
ccr start
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:3456/health
```

`apiKeyHelper` のパスと実行権限も確認する。

### モデルが勝手に変わる

CCR の Provider に未登録のモデル名を指定している。`/model` と `/status`、応答の `model` を確認し、Provider の登録名に合わせる。

### エージェントチームが起動しない

- `.claude/settings.json` の `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS` が `1` か。
- `teammateMode` が `auto` か。
- Claude Code のバージョンが agent teams に対応しているか。
- サブエージェントのモデル（`CLAUDE_CODE_SUBAGENT_MODEL`）が CCR に登録されているか。
- **対話セッションで起動しているか**。`claude -p` ではチームが形成されず、通常のサブエージェントになる。
- チームにするには Agent 呼び出しに `name` を付けているか（例: `name: "core-1"`）。
- ワークスペースが trust 済みか。未 trust だと `.claude/agents/` の定義が復元されないことがある。

### `apiKeyHelper overriding saved Console key` 警告

CCR の `apiKeyHelper` と保存済みの Console key が併存している。Nexum 接続には影響しない。気になる場合は `/logout` で保存済みキーを消す。

### auto mode の safety check 警告

`CLAUDE_CODE_AUTO_MODE_SERVER=0` により server-side classifier を無効化しているため、2027 年以降の auto mode に関する通知が出ることがある。ローカルの auto mode は動作する。アクションがブロックされる場合は `--permission-mode manual` または `acceptEdits` を使う。

### オートコンパクトの hook が失敗する

```bash
python3 ~/.claude/hooks/compact_checkpoint.py --help
```

存在しない場合は hook 設定を外す。失敗しても会話自体は継続するが、checkpoint は残らない。

### 403 Unavailable models

Nexum のプラン制限。CCR の不具合ではない。Ultra Pass 以上が必要なモデルを外すか、プランを変更する。

## 11. セキュリティ

- Nexum API キーを Git にコミットしない。
- `.claude/settings.local.json` は Git 管理外のままにする。
- CCR の管理トークン付き URL を共有しない。
- Gateway（3456）と管理画面（3458）をインターネットへ公開しない。
- 原音・実顧客音声・未許諾の音声 fixture をコミットしない。
- `~/.claude/checkpoints/` には秘密情報を残さない。心配な場合は手動で削除する。
