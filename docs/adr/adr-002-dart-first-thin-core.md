# ADR-002: Dart First と薄い独自 Core

- **ID:** ADR-002
- **タイトル:** Dart First アプローチと薄い独自 Core、第三者型の非公開化
- **Status:** proposed
- **日付:** 2026-12-10
- **決裁者:** 人間・未承認
- **根拠文書:**
  - `docs/technical-proposal-v0.1.md` Section 4
  - `docs/design/core-contracts.md`
  - `CLAUDE.md` プロジェクト概要・データ契約

## Context

Flutter/Dart エコシステムには複数の音声処理ライブラリが存在するが、以下の課題がある:
- 小規模な Dart ラッパーはメンテナー不足・API 不安定・上流停止のリスクが高い
- 既存 OSS の型を公開 API に露出させると、依存変更時に破壊的変更が発生する
- 全面 Fork は上流追従コストと Android/iOS 対応の不確実性を伴う

一方で、数値計算・コーデック・AI 推論を全て独自実装するのは検証負担が大きく現実的ではない。

提案書 v0.1 Section 4 で「薄い独自 Dart コア + 成熟 OSS」が推奨案として採択された。

## Decision

1. **Dart First:** Pure Dart で実装可能な部分（PCM 型、時間軸、バッファ所有権、有界キュー、キャンセル、直列処理グラフ、Compaction、TimeMap、Alignment）は Dart で独自実装する。Native コードは OS 公式 API 連携と成熟 OSS の FFI 呼び出しに限定する。

2. **薄い独自 Core:** `schnee_audio_core` は Dart SDK のみを依存とし、第三者 OSS に依存しない。全パッケージの基底契約を定義する。

3. **第三者型の非公開化:** 公開 API に第三者 OSS の型（sherpa-onnx、Opus、SpeexDSP 等）を露出させない。内部で FFI を通じて利用し、公開インターフェースは SDK 独自の型（`AudioFrame`, `TimeMap`, `SpeakerResult` 等）に変換して返す。

4. **依存方向の固定:**
   - `core` ← `dsp` ← `ml`
   - `core` ← `flutter`
   - 循環依存を禁止する

5. **小規模ラッパーの不採用:** Stars/Forks が基準未満、メンテナーが不明、最終更新が古い Dart パッケージ（record, coast_audio, fftea, audio_processing, Audio Kit for Dart）は原則不採用とする。

## Consequences

**良い影響:**
- 依存変更時の公開 API 互換性を維持できる
- Pure Dart 部分は Dart VM/AOT で直接テスト可能
- OSS 差し替えが内部変更に留まる
- 不要な依存がアプリに混入しない

**悪い影響:**
- FFI バインディングの作成・保守コストが発生する
- Native ビルドパイプライン（Android NDK、iOS Xcode）が必要
- 既存 Dart ラッパーの便利機能を利用できない

**制約:**
- FFI 生成には `ffigen` を使用するが、生成コードのレビューと手修正が必要な場合がある
- Native アセットの配布には `native_assets` またはプラットフォーム別ビルドが必要

## Alternatives

1. **既存 Flutter OSS 直接利用:** 短工期だが API 統一困難・小規模 OSS 依存のため PoC 限定
2. **Audio Kit 等の全面 Fork:** 上流停止リスク・Android 対応不確実のため不採用
3. **完全自作:** 数値・コーデック・推論の検証負担が大きすぎるため不採用

## 証跡

- `docs/technical-proposal-v0.1.md` Section 4: Build vs Buy 比較表
- `docs/investigation/oss-audit-dsp-system.md`: 小規模 Dart ラッパーの REJECT 判定
- `docs/design/core-contracts.md`: Pure Dart による契約定義
- `CLAUDE.md` プロジェクト概要: 推奨構成の明記
