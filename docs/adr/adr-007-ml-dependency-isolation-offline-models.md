# ADR-007: ML依存分離・モデルのオフライン供給

- **ID:** ADR-007
- **タイトル:** ML依存の分離とモデルのオフライン供給、自動ダウンロード禁止
- **Status:** proposed
- **日付:** 2026-12-10
- **決裁者:** 人間・未承認
- **根拠文書:**
  - `docs/technical-proposal-v0.1.md` Section 4, 11
  - `docs/investigation/oss-audit-ai-ml.md`
  - `CLAUDE.md` プロジェクト概要
- `docs/design/core-contracts.md` (v0.2-draft)

## Context

音声AI（VAD、Embedding、Diarization）は急速に進化する分野であり、特定のモデル・ランタイムへの強い結合はSDKの寿命を縮める。また、モデルファイルの自動ダウンロードはネットワーク通信禁止（ADR-001）と矛盾する。

**重要な事実:** 現時点で正式採用承認済みのAI/ML依存はゼロである。sherpa-onnxはG6（実働メンテナー>=2）FAILが一次証跡で確定し正式採用不可である。Silero VADはG6 PASS確定の候補だが、CVE照合とSBOM生成が未達のため正式承認には至っていない。

## Decision

1. **ML依存をschnee_audio_mlに閉じる:** VAD・Embedding・Diarization・モデル管理は `schnee_audio_ml` パッケージ内に限定する。core/dsp/flutterはMLに依存しない。
2. **モデルはアプリが供給する:** モデルファイルはアプリがパスまたはアセットとしてSDKに渡す。SDKはモデルを自動ダウンロードしない。
3. **モデル完全性の検証:** SDKは受け取ったモデルのdigest（SHA-256等）を検証する。不一致・破損・未配置は構造化エラーで通知し、録音を継続する。
4. **公開APIにML固有型を露出しない:** SpeakerResult等のSDK独自型に変換して返す。sherpa-onnxやONNX Runtimeの型は内部に閉じる。
5. **オプション機能の分離:** MLを使わないアプリのビルドに推論ライブラリやモデルが混入しないことを検証する。
6. **正式採用はハードゲート通過後:** POC_ONLYの依存を本番コードに組み込まない。採用判断は人間の承認を要する。

## Consequences

**良い影響:**
- MLを使わないユースケースで不要なバイナリ・依存を排除
- モデル更新がアプリリリースサイクルに整合
- ネットワーク通信なしで全機能が動作
- ML OSSの差し替えが公開APIに影響しない

**悪い影響:**
- アプリ開発者がモデルファイルの配布・バージョン管理を行う必要がある
- 初回導入時のセットアップコストが増加
- 正式採用可能なML依存がゼロの現状ではP0のML機能提供がBLOCKED

**現在の適用状況:**
- sherpa-onnx: 正式採用不可（G6 FAIL確定。PoC比較対象のみ）
- Silero VAD: 候補評価中（G6 PASS確定。G2 CVE照合・SBOM生成が残作業）
- ONNX Runtime: 単独追加候補として一次評価中（条件付。公式ビルドのテレメトリ遮断が採用条件）
- whisper.cpp: REJECT（モデルライセンスFAIL）
- pyannote.audio: REJECT（サーバー向け、ゲート付きモデル）

## Alternatives

1. **モデル自動ダウンロード:** ADR-001と矛盾するため不採用
2. **ML依存をcoreに組み込む:** 不要な依存の混入を招くため不採用
3. **ML固有型の公開API露出:** 依存変更時の破壊的変更リスクのため不採用

## 証跡

- `docs/technical-proposal-v0.1.md` Section 4: schnee_audio_mlの責務定義
- `docs/technical-proposal-v0.1.md` Section 11: ADR-007候補
- `docs/investigation/oss-audit-ai-ml.md`: AI/ML系OSSのハードゲート検証結果
- `CLAUDE.md` チームルール6: 未承認のOSS・モデルを追加しない
