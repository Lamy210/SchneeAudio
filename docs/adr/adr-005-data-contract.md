# ADR-005: データ契約（PCM・sample clock・TimeMap）

- **ID:** ADR-005
- **タイトル:** PCM・sample clock・TimeMapのデータ契約
- **Status:** proposed
- **日付:** 2026-12-10
- **決裁者:** 人間・未承認
- **根拠文書:**
  - `docs/design/core-contracts.md` (v0.2-draft)
  - `packages/schnee_audio_core/lib/src/contracts.dart`
  - `docs/technical-proposal-v0.1.md` Section 5.1

## Context

SchneeAudio SDK は複数のパッケージ（core, dsp, ml, flutter, pipeline）で構成され、音声データの生成・変換・解析・保存を行う。時間軸・フォーマット・バッファ所有権・エラー処理の契約が統一されていないと、リサンプル後の時刻ズレ、Isolate 間でのデータ破損、リアルタイムパスでの GC 停止、話者統合の誤りなどが発生する。

提案書 v0.1 Section 5.1 でデータ契約の原則が示されたが、実装段階で以下の未解決事項（C-01〜C-05）が特定された。core-revision エージェントによる v0.2 改訂で C-01/C-02/C-03 が解消され、ML エラー型と SpeakerResult/ChunkPlan の枠定義が追加された。

## Decision

### 1. 時間軸の正本

- 原音の sample frame index（64bit 符号付き整数）を唯一の時間軸とする。
- 区間は半開区間 `[start, end)` で表現する。
- 異なるクロックやフォーマットを暗黙に混在させない。

### 2. AudioFormat / AudioFrame の不変契約

- `AudioFormat` は immutable。フィールド変更は新しいインスタンス生成と `formatRevision` インクリメントを要する。
- `AudioFrame` は factory コンストラクタで `data.length == sampleCount * channelCount * bytesPerSample(format.sampleFormat)` を検証し、不一致時は `FormatMismatchError` を投げる（C-02 解消）。
- `startPosition` は非負整数。
- borrowed view はコールバックスコープ内に限定。Isolate 間転送は owned コピーのみ。

### 3. TimeMap の piecewise mapping 構造

- `TimeMapEntry` は派生側・原音側の sample rate を区別する。`derivedStart`/`derivedEnd` は派生側クロック、`sourceStart`/`sourceEnd`/`gapBefore` は原音クロックで表現される（C-01 解消）。
- `TimeMap` に `sourceSampleRate` と `derivedSampleRate` フィールドを追加。リサンプルを行わない場合は両者は同一。
- `resamplerDelaySamples` は**派生側サンプルレート（`derivedSampleRate`）換算**の sample 数として定義する。
- `entries` は不変（unmodifiable）。コンストラクタは防御コピーを行い、ゲッターは unmodifiable view を返す。変更が必要な場合は新しい `TimeMap` インスタンスを生成し `revision` をインクリメントする（C-03 解消）。
- 削除した音声信号を復元できるとは主張しない。
- `inputDigest` 不一致は `DataIntegrityError` で拒否する。

### 4. Buffer Ownership と Isolate 転送ルール

- `owned`: フレームがバッファの唯一の所有者。dispose で解放可能。
- `borrowed`: 元の所有者が存在し、借用期間中は mutate しない。有効期間はコールバックスコープ内。
- Isolate 間転送は `owned` コピーのみ許容。borrowed view の無制限転送を禁止。
- 二重解放を禁止。`owned` フレームの dispose は冪等。
- コピー発生回数を計測メトリクスとして記録。

### 5. Strict Realtime Callback 禁止事項

OS オーディオスレッドから呼び出される関数では以下を禁止:
- Dart ヒープアロケーション
- 同期 I/O
- ML 推論
- GC を誘発する操作
- ロック取得

strict realtime path では Native メモリへの書き込みと有界リングバッファへの enqueue のみを行う。違反検出の静的解析ルールは [UNKNOWN]（UKN-01）。

### 6. エラー階層とキャンセル契約

```
SchneeAudioError (abstract)
├── FormatMismatchError
├── DataIntegrityError
│   └── ModelDigestMismatchError  # ML モデルハッシュ不一致
├── BufferOverflowError
├── CancellationError
├── ResourceExhaustedError
├── PipelineError
└── ModelNotPlacedError           # ML モデル未配置
```

- `ModelNotPlacedError` / `ModelDigestMismatchError` は SDK 定義の構造化エラー。公開 API に含める（ML-01 要件対応）。
- ログ秘匿: digest 全文・ディレクトリパスは既定ログに出力しない。
- `CancellationToken` は協調的キャンセル。原子操作を強制中断しない。

### 7. SpeakerResult / ChunkPlan の枠定義（UKN-05）

- `SpeakerResult`: セッションスコープの話者識別結果。異モデル Embedding の直接比較を禁止。短時間・雑音・同時発話では `speakerId = "UNKNOWN"` を許容。
- `ChunkPlan`: 長時間録音の分割保存計画。SDK は計画とファイルを返すのみ。
- 未確定フィールド（confidence 型・範囲、encodedFormat 列挙値、processingProfile 構造）は [UNKNOWN] 維持。Lane 5 が具体化を担当。

### 8. ClippingInfo の扱い

ClippingInfo は `schnee_audio_dsp` パッケージの内部型とし、Core 契約には含めない。DSP 固有の診断情報であり、Core のデータ契約とは独立している。

## Consequences

**良い影響:**
- リサンプル経路の時刻復元が sample 精度で検証可能になる（C-01 解消）
- 不正な AudioFrame がリリースビルドで下流に伝播することを防止（C-02 解消）
- TimeMap の revision 管理が不変性により保証される（C-03 解消）
- ML エラーが構造化され、録音継続と診断情報の両立が可能
- 異モデル Embedding の誤比較を型レベルで防止

**悪い影響:**
- AudioFrame 生成時に検証コストが発生（ただし軽量な整数演算）
- TimeMap 変更時に毎回新インスタンス生成が必要（メモリ圧は PoC で評価）
- UKN-01（realtime 静的解析）が未解決のため、コードレビュー依存の検証が続く
- SpeakerResult/ChunkPlan の詳細契約が未確定のため、Lane 5 着手時に追加設計が必要

**制約:**
- P0 では pcmInt16 / pcmFloat32 のみを対象。pcmInt24 は契約上定義済みだが実装は P1 以降
- TimeMap のバイナリ永続化形式は [UNKNOWN]（UKN-04）。P0 ではメモリ上のみの可能性
- Isolate 間シリアライズ形式は [UNKNOWN]（UKN-03）。PoC で性能比較が必要

## Alternatives

1. **assert のみでの検証:** リリースビルドで不正データが伝播するリスクがあるため不採用
2. **TimeMap の可変 List:** revision 増加時の整合性保証が困難なため不採用
3. **resamplerDelaySamples を原音クロック基準:** 派生側出力との整合計算が複雑化するため不採用
4. **ML エラーを Core に含めない:** ML-01 要件（モデル未配置・ハッシュ不一致の明示）を満たせないため不採用
5. **ClippingInfo を Core に含める:** strict realtime パスでの構造体構築が禁止事項に抵触するため不採用

## 証跡

- `docs/design/core-contracts.md` (v0.2-draft): 全契約の詳細仕様
- `packages/schnee_audio_core/lib/src/contracts.dart`: Dart スケルトン実装
- `docs/technical-proposal-v0.1.md` Section 5.1: データ契約の原案
- Lane 6c 指摘事項（C-01〜C-05）: core-revision による解消報告
- `docs/design/dsp-pipeline.md` §1.4: resamplerDelaySamples の派生側クロック基準との整合
