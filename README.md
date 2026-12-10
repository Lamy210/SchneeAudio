# SchneeAudio

Android / iOS 向けのオンデバイス音声処理 SDK（Dart First）。

録音・PCM 変換・音響解析・音声 AI の前後処理を端末内で共通化する。クラウド API、バックエンド、通信、認証、課金は対象外。利用アプリは、SDK が返す派生音声・区間マップ・品質指標を任意の処理先へ渡せる。

- 方針: 薄い Pure Dart コア + 成熟した OSS / OS 公式 API
- 対象: Android 11（API 30）以降 / iOS 15 以降 / ARM64（PoC で確定）
- ライセンス候補: Apache-2.0

## ドキュメント

- 技術調査・要件定義・開発提案書 v0.2: `docs/technical-proposal-v0.2.md`
  （PR #1 / `docs/technical-proposal-v0.1` ブランチ。Draft / PoC 承認用。v0.1 は履歴）
- レーン別ゲート: `docs/design/lane-gates.md`
- Claude Code セットアップ: [`docs/claude-code-setup.md`](docs/claude-code-setup.md)
- エージェントチームの作業ガイド: [`CLAUDE.md`](CLAUDE.md)

## 開発

実装済み（Pure Dart）: `packages/schnee_audio_core`（契約・Compaction・TimeMap・Alignment）、
`packages/schnee_audio_dsp`（PCM変換・WAV・ゲイン/レベル）。ML / Flutter / Speex FFI はゲート待ち。

Claude Code では、CCR Gateway を起動したうえでリポジトリの設定を使う。

```bash
ccr start --no-open
claude
```

複数パッケージにまたがる作業は `/audio-team` でチームを編成する。詳細は
[`docs/claude-code-setup.md`](docs/claude-code-setup.md) を参照。
