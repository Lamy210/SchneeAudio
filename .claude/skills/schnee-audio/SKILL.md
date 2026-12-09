---
name: schnee-audio
description: SchneeAudio のオンデバイス音声 SDK を実装・レビューするときの不変条件、データ契約、検証手順。パッケージ追加や音声処理の変更前に読む。
---

# schnee-audio

SchneeAudio の実装・レビューで守る不変条件をまとめる。

## スコープ

- 端末内で完結する録音・PCM・音響解析・音声 AI 前後処理。
- 外部通信、認証、課金、バックエンド、独自推論ランタイムは対象外。
- 推奨構成は薄い Pure Dart コア + 成熟 OSS / OS 公式 API。

## 不変条件

1. **時間軸**は原音 sample frame index（64bit 整数）。区間は `[start, end)`。
2. `stream ID` と `format revision` を必ず保持する。異なるクロックを混在させない。
3. リサンプルは有理数比と丸め規則を固定し、参照試験で確認する。
4. `TimeMap` は piecewise mapping。削除区間、resampler delay、gap、revision、入力 digest を持つ。
5. 削除した音声を復元できると主張しない。
6. 音声は immutable な記述子 + 明示的 ownership。borrowed view を Isolate 越えで無制限に使わない。
7. strict realtime callback で Dart アロケーション・同期 I/O・推論をしない。
8. 未対応形式・形式不一致は暗黙変換せず、構造化エラーで拒否する。
9. 録音の欠落・中断・復旧不能を隠さない。
10. SDK から外部通信しない。モデル自動ダウンロードもしない。

## パッケージ境界

| パッケージ | 置くもの | 置かないもの |
|---|---|---|
| `schnee_audio_core` | PCM、型、時間軸、バッファ、契約、公開 API | Flutter、第三者型、I/O |
| `schnee_audio_dsp` | 変換、リサンプル、WAV、ゲイン、解析 | 公開契約の変更 |
| `schnee_audio_ml` | VAD、Embedding、モデル管理、worker | ネットワーク、自動 DL |
| `schnee_audio_flutter` | Android/iOS 録音・再生・セッション | ML への強制依存 |

公開 API に第三者 OSS の型を出さない。依存循環を作らない。

## 検証

```bash
dart analyze
dart format --output=none --set-exit-if-changed .
dart test
# Flutter パッケージが関与する場合
flutter analyze
flutter test
```

- 実行していない確認を `PASS` と書かない。
- 実機性能・音質・欠落 0 は、端末・OS・ビルド種別・fixture を記録した実測だけを根拠にする。
- 証跡の語彙: `PASS` / `FAIL` / `BLOCKED` / `NOT_RUN` / `UNKNOWN`。

## レビュー観点

- 契約違反、時刻の取り違え、データ欠落の隠蔽。
- 形式不一致・破損入力・長さオーバーフロー・NaN / 飽和。
- キュー飽和時の録音優先、モデル OOM / digest 不一致 / 権限拒否の明示処理。
- 外部通信 0 件、ログへの原音・Embedding・secret 混入なし。
- 未承認 OSS / モデルの採用がないこと。
