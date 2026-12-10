# SchneeAudio Core データ契約仕様書

- 版: v0.2-draft
- 対象: `packages/schnee_audio_core`
- 依存: Dart SDK のみ
- 状態: v0.2-draft rev.3。`schnee_audio_core` に実装済み（contracts / pipeline_types / bounded_queue / timeline / compaction / alignment）。テストは `dart test` で検証

## 1. 概要

本文書は SchneeAudio SDK の全パッケージが従うデータ契約を定義する。時間軸、音声形式、バッファ所有権、エラー処理、処理グラフのインターフェースについて、型レベルと文書レベルで強制する事項を定める。

**原則:**
- 時間軸の正本は原音の sample frame index（64bit 符号付き整数）。
- 区間は半開区間 `[start, end)` で表現する。
- 異なるクロックやフォーマットを暗黙に混在させない。
- 未対応形式・形式不一致は暗黙変換せず、構造化エラーで拒否する。
- strict realtime callback では Dart アロケーション・同期 I/O・推論を行わない。

## 2. PCM / AudioFrame 型定義

### 2.1 SampleFormat

PCM サンプルのビット深度とエンコーディングを表す列挙型。

| 値 | 説明 |
|---|---|
| `pcmInt16` | 16bit 符号付き整数（リトルエンディアン） |
| `pcmInt24` | 24bit 符号付き整数（リトルエンディアン、3バイトパック） |
| `pcmFloat32` | 32bit IEEE 754 浮動小数点（-1.0 〜 1.0 正規化） |

**契約:**
- Int16/Float32 変換時は飽和（clipping）と NaN/Inf 検証を必須とする。
- 未対応フォーマット（例: Int8, Int32, Float64, A-law, mu-law）は `UnsupportedFormatError` で拒否する。

### 2.2 AudioFormat

音声ストリームの不変記述子（immutable descriptor）。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `sampleRate` | `int` | Y | サンプリングレート（Hz）。正の整数。 |
| `channelCount` | `int` | Y | チャネル数。1（モノラル）または 2（ステレオ）を P0 対象とする。 |
| `sampleFormat` | `SampleFormat` | Y | サンプルフォーマット。 |
| `streamId` | `String` | Y | ストリーム識別子。同一セッション内で一意。 |
| `formatRevision` | `int` | Y | フォーマット改訂番号。デバイス変更・中断時にインクリメント。 |

**契約:**
- `AudioFormat` は immutable である。フィールド変更は新しいインスタンス生成と `formatRevision` の更新を要する。
- `streamId` が異なるストリームの sample position を直接比較してはならない。
- `formatRevision` が異なるフレーム間の連続性を仮定してはならない。

### 2.3 AudioFrame

PCM データの最小転送単位。

| フィールド | 型 | 説明 |
|---|---|---|
| `format` | `AudioFormat` | このフレームのフォーマット記述子。 |
| `startPosition` | `int` | 原音における開始 sample frame index（64bit）。 |
| `data` | `TypedData` | PCM バッファ（Uint8List / Int16List / Float32List）。 |
| `sampleCount` | `int` | このフレームに含まれる sample frame 数。 |

**契約:**
- 区間は `[startPosition, startPosition + sampleCount)`。
- `data.length` は `sampleCount * channelCount * bytesPerSample(format.sampleFormat)` と一致しなければならない。
- `startPosition` は負であってはならない。
- `startPosition` は当該フレーム自身のクロック（`format.sampleRate`）における生値（補正前）である。TimeMap の derived 座標とは compaction・リサンプル遅延のため一致しない場合がある。フレームレベルでの遅延補正（`startPosition` からの `resamplerDelaySamples` 減算等）は禁止する。時刻復元は TimeMap エントリ相対で行う（§3.2 参照）。
- `AudioFrame` は borrowed view または owned buffer のいずれかとして作成される。詳細は Section 4 を参照。

## 3. TimeMap 構造

TimeMap は派生音声区間から原音区間への piecewise mapping を保持する。非破壊編集・無音除去・リサンプル後の時刻復元に使用する。

### 3.1 TimeMapEntry

単一のマッピング区間。

| フィールド | 型 | 説明 |
|---|---|---|
| `derivedStart` | `int` | 派生音声の開始 sample index（派生側サンプルレート基準）。 |
| `derivedEnd` | `int` | 派生音声の終了 sample index（exclusive、派生側サンプルレート基準）。 |
| `sourceStart` | `int` | 対応する原音の開始 sample index（原音サンプルレート基準）。 |
| `sourceEnd` | `int` | 対応する原音の終了 sample index（exclusive、原音サンプルレート基準）。 |
| `gapBefore` | `int?` | 直前のエントリとの間に削除された区間がある場合、その長さ（原音サンプルレート基準の sample 数）。null なら連続。 |

**契約:**
- `derivedStart < derivedEnd` かつ `sourceStart < sourceEnd`。
- エントリは `derivedStart` の昇順にソートされ、重複しない。
- gap を跨ぐ外部時刻復元は分割または曖昧（ambiguous）として扱う。
- `derivedStart`/`derivedEnd` は派生側のサンプルレート、`sourceStart`/`sourceEnd`/`gapBefore` は原音のサンプルレートで表現される。両者のサンプルレートが異なる場合（リサンプル後など）、変換には `TimeMap.derivedSampleRate` および `TimeMap.sourceSampleRate` を用いる。

### 3.2 TimeMap

| フィールド | 型 | 説明 |
|---|---|---|
| `entries` | `List<TimeMapEntry>` | マッピングエントリ。**不変（unmodifiable）**。外部から変更できない。コンストラクタは防御コピーを行い、ゲッターは unmodifiable view を返す。revision 増加時は新インスタンスを生成する。 |
| `sourceStreamId` | `String` | 原音ストリーム ID。 |
| `sourceFormatRevision` | `int` | 原音フォーマットリビジョン。 |
| `sourceSampleRate` | `int` | 原音のサンプルレート（Hz）。`sourceStart`/`sourceEnd`/`gapBefore` のクロック基準。 |
| `derivedSampleRate` | `int` | 派生音声のサンプルレート（Hz）。`derivedStart`/`derivedEnd` のクロック基準。リサンプルを行わない場合は `sourceSampleRate` と同一。 |
| `resamplerDelaySamples` | `int` | リサンプラーによる遅延補正量。**派生側サンプルレート（`derivedSampleRate`）換算**の sample 数。0 なら遅延なし。dsp-pipeline.md §1.4 の設計と整合。 |
| `inputDigest` | `String?` | 入力データのダイジェスト（SHA-256 hex 等）。完全性検証用。 |
| `revision` | `int` | TimeMap 自身の改訂番号。再処理時にインクリメント。 |

**契約:**
- 削除した音声信号を復元できるとは主張しない。
- `inputDigest` が一致しない入力は `DataIntegrityError` で拒否する。
- `revision` は同一ソースに対する再処理で必ず増加する。
- `entries` は不変である。外部からの追加・削除・並べ替えは禁止。変更が必要な場合は新しい `TimeMap` インスタンスを生成し、`revision` をインクリメントする。
- `resamplerDelaySamples` は常に `derivedSampleRate` 基準で解釈する。原音レート基準への変換が必要な場合は `delay * sourceSampleRate / derivedSampleRate`（有理数比、floor 丸め）を用いる。
- リサンプル時の出力サンプル数計算は `floor(input_samples * out_rate / in_rate)` とする（dsp-pipeline.md §1.2 と整合）。

#### 3.2.1 resamplerDelaySamples の符号規約・適用タイミング・復元規則

**符号規約:** `resamplerDelaySamples` は非負整数（>= 0）とする。派生音声が原音に対して遅れる方向を正とする（因果 FIR フィルタの群遅延）。負値が渡された場合は TimeMap 構築時に `FormatMismatchError` で拒否する。

**適用タイミング（一度だけ原則）:** 遅延補正は DSP 段で「原音区間に対応する生リサンプル出力の位置」を算出する際に一度だけ適用する。

- 生派生位置の算出: `d_raw(s) = floor(s * derivedSampleRate / sourceSampleRate) + resamplerDelaySamples`
- 逆変換（生フレームのみ）: `s = floor((d_raw - resamplerDelaySamples) * sourceSampleRate / derivedSampleRate)`。ただし `d_raw >= resamplerDelaySamples` の場合のみ有効。未満の場合は原音に存在しない先行領域であり、復元不可として扱う。

**TimeMap エントリとの関係:** `entries` の `derivedStart`/`derivedEnd` は compaction 後の派生ストリーム座標（先頭エントリの `derivedStart = 0`）。遅延は DSP の切り出し時点で織り込み済みであり、エントリに対して遅延オフセットを再付与してはならない。復元クエリはエントリ相対の piecewise 変換で行い、`resamplerDelaySamples` の再減算は禁止する（二重補正防止）:

```
s = entry.sourceStart + floor((d - entry.derivedStart) * sourceSampleRate / derivedSampleRate)
```

ここで `d` は compaction 後派生ストリームの sample index、`s` は復元された原音の sample frame index。

**終端（排他的終端）の写像:** 区間 `[derivedStart, derivedEnd)` の復元では、始端は上式を適用し、終端は次を適用する。(1) `derivedEnd` がエントリの `derivedEnd` と一致する場合は `entry.sourceEnd` へ正確に一致させる（floor の切り捨て誤差を持ち込まない）。(2) 非可除ケースで floor により終端が空範囲へ潰れる場合は、`sourceStart + 1` へ clamp し、かつ `entry.sourceEnd` を超えない。これらは上式の解釈の固定であり、式自体の変更ではない。非可除ケースのテストで固定する（例: derived `[0,3)` → source `[0,10)`、レート比 3:1）。なお位置変換の乗算は Dart native の 64bit 整数を前提とする（Web 非対象）。

**フィールドの役割:** `TimeMap.resamplerDelaySamples` は来歴・検証用メタデータである（インパルス応答実測値との一致確認等に使用。dsp-pipeline.md §1.4 参照）。上記エントリ相対復元クエリの演算数として直接使用してはならない。

## 4. Buffer Ownership と Isolate 間受け渡し

### 4.1 所有権モデル

| モード | 説明 | 使用場面 |
|---|---|---|
| `owned` | フレームがバッファの唯一の所有者。dispose で解放可能。 | キュー投入後、処理結果出力。 |
| `borrowed` | 元の所有者が存在し、借用期間中は元データを mutate しない。 | コールバック内での一時的参照。 |

**契約:**
- borrowed view を Isolate 間に無制限に渡さない。Isolate 間転送は `owned` コピーのみを許容する。
- borrowed view の有効期間はコールバックのスコープ内に限定する。
- 二重解放（double-free）を禁止する。`owned` フレームの dispose は冪等でなければならない。
- コピー発生回数を計測メトリクスとして記録する。

### 4.2 Strict Realtime Callback 禁止事項

OS のオーディオスレッド（Android AudioRecord callback, iOS AVAudioEngine render block）から呼び出される関数では以下を禁止する:

- Dart ヒープアロケーション（new, List.filled, String 生成等）
- 同期 I/O（File.readSync, http.get 等）
- ML 推論（sherpa, ONNX Runtime 等の呼び出し）
- ガベージコレクションを誘発する操作
- ロック取得（Mutex, Semaphore の待機）

**契約:**
- strict realtime path では Native メモリへの書き込みと有界リングバッファへの enqueue のみを行う。
- 違反はコンパイル時または静的解析で検出することを目標とする（[UNKNOWN] 具体的な lint ルールは未確定）。

## 5. エラー型とキャンセル契約

### 5.1 エラー階層

```
SchneeAudioError (abstract)
├── FormatMismatchError      # フォーマット不一致、未対応形式
├── DataIntegrityError       # digest 不一致、破損データ
│   └── ModelDigestMismatchError  # ML モデルファイルのハッシュ不一致
├── BufferOverflowError      # 有界キュー飽和、リングバッファオーバーフロー
├── CancellationError        # 明示的キャンセル
├── ResourceExhaustedError   # OOM、ストレージ不足
├── PipelineError            # 処理グラフ内の失敗（原因エラーをラップ）
└── ModelNotPlacedError      # ML モデルファイル未配置
```

**契約:**
- 全てのエラーは構造化された情報を持つ（エラーコード、メッセージ、関連する streamId/formatRevision。sampleRange は現行実装には含まれない）
- **例外種別の使い分け:** 引数前提の違反（範囲・空文字列・負値など API 前提条件）は `ArgumentError`、ストリーム/フォーマット/TimeMap 構造の不整合は `FormatMismatchError`（`SchneeAudioError` 階層）で表す。
- 例外を catch せずに無視してはならない。
- フォーマット不一致は暗黙変換を試みず、即座に `FormatMismatchError` を投げる。

#### 5.1.1 ML エラー型

| エラー型 | 親クラス | エラーコード | 用途 |
|---|---|---|---|
| `ModelNotPlacedError` | `SchneeAudioError` | `MODEL_NOT_PLACED` | 指定パスにモデルファイルが存在しない。VAD/Embedding をスキップし録音を継続する（ML-01）。 |
| `ModelDigestMismatchError` | `DataIntegrityError` | `MODEL_DIGEST_MISMATCH` | モデルファイルの digest が期待値と一致しない。推論を開始せずスキップする。 |

**公開方針:** これらのエラー型は SDK 自身が定義する構造化エラーであり、「公開 API に第三者 OSS の型を露出させない」ルールの対象外である。ML-01 要件（モデル未配置・ハッシュ不一致・OOM を明示し録音を継続）を満たすため、公開 API に含める。

**診断情報とログ秘匿:**
- `ModelNotPlacedError`: `modelPath`（ファイル名のみ、ディレクトリパスは秘匿）、`streamId`（該当する場合）。
- `ModelDigestMismatchError`: `expectedDigestPrefix`（先頭8桁）、`actualDigestPrefix`（先頭8桁）、`modelIdentifier`（モデル名+バージョン）。digest 全文は NFR-08（ログ秘匿）に従い既定ログに出力しない。
- 両エラーとも `formatRevision` は null を許容する（モデルロード段階ではストリーム未開始の場合があるため）。

### 5.2 キャンセル

- `CancellationToken` を処理グラフの入力として受け取る。
- トークンがキャンセル済みであれば、次の処理ステップに進まず `CancellationError` を返す。
- キャンセルは協調的であり、現在実行中の原子操作を強制中断しない。
- キャンセル後のリソース解放は確実に行う（finally / dispose パターン）。

## 6. 直列処理グラフインターフェース

### 6.1 AudioProcessor

単一入出力の処理ノード。

```dart
abstract class AudioProcessor {
  /// 入力フォーマット契約。null なら任意フォーマットを受け入れる。
  AudioFormat? get requiredInputFormat;

  /// 出力フォーマット契約。null なら入力と同じフォーマット。
  AudioFormat? get outputFormat;

  /// フレームを処理する。strict realtime path では呼ばない。
  Future<AudioFrame> process(AudioFrame input, CancellationToken token);

  /// 内部状態をフラッシュ。終端処理や区切りで使用。
  Future<void> flush();

  /// 内部状態をリセット。同じプロセッサを再利用する場合。
  Future<void> reset();

  /// リソースを解放。呼び出し後は再利用不可。
  Future<void> dispose();
}
```

### 6.2 処理グラフ制約

- P0 では直列チェーン（Chain）と単純分岐（Split）のみをサポートする。
- 任意 DAG、循環参照、動的再構成は対象外。
- チェーン全体の `requiredInputFormat` は先頭ノードの契約に従う。
- ノード間のフォーマット不一致は構築時に `FormatMismatchError` で検出する。

## 7. 有界キューとリングバッファ

### 7.1 BoundedQueue

- 容量上限（capacity）をコンストラクタで指定する。
- 満杯時の enqueue は `BufferOverflowError` を返すか、ドロップポリシーに従う。
- ドロップポリシー: `dropOldest`, `dropNewest`, `reject`。デフォルトは `reject`。
- ドロップ発生時は通知イベントを発行する（未通知ドロップを禁止）。

### 7.2 RingBuffer

- Native callback から Dart 側へのデータ転送に使用する固定長バッファ。
- 読み書きポインタは atomic に更新する。
- オーバーラン/アンダーランはカウンタで記録し、イベントで通知する。

## 8. SpeakerResult / ChunkPlan 契約草案（UKN-05）

本章は提案書 v0.1 §5.1 の記述に基づき、SpeakerResult および ChunkPlan の契約枠を定義する。未確定フィールドは [UNKNOWN] のまま維持し、推測で埋めない。

### 8.1 SpeakerResult

話者識別結果の最小単位。セッションスコープでのみ有効。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `speakerId` | `String` | Y | セッション内話者識別子。不明な場合は `"UNKNOWN"` を使用する。 |
| `startPosition` | `int` | Y | 発話区間の開始 sample frame index（原音基準）。 |
| `endPosition` | `int` | Y | 発話区間の終了 sample frame index（exclusive、原音基準）。 |
| `confidence` | `double?` | N | 信頼度スコア。不明なら null。型・範囲は [UNKNOWN]（PoC で校正）。 |
| `modelId` | `String` | Y | 使用した Embedding モデル識別子（モデル名 + バージョン）。 |
| `processingRevision` | `int` | Y | 処理リビジョン。再統合時にインクリメント。 |
| `isOverlap` | `bool` | Y | 同時発話（overlap）区間かどうか。 |

**契約:**
- **異モデル Embedding の直接比較を禁止する。** 異なる `modelId` を持つ SpeakerResult の Embedding ベクトルを比較してはならない。比較を行う場合は同一モデル版に統一すること。
- セッションを跨ぐ恒久話者 ID は初期対象外。`speakerId` はセッション内で一意であれば十分である。
- 短時間・雑音・同時発話では `speakerId` を `"UNKNOWN"` とすることを許容する。無理な確定は行わない。
- overlap 区間は `isOverlap = true` で明示する。cannot-link 制約（local-ml-pipeline.md §7.2）の入力として使用する。

### 8.2 ChunkPlan

長時間録音の分割保存計画。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `sourceSpanStart` | `int` | Y | 原音の開始 sample frame index。 |
| `sourceSpanEnd` | `int` | Y | 原音の終了 sample frame index（exclusive）。 |
| `paddingSamples` | `int` | Y | チャンク前後のパディング（sample 数）。境界の誤認識防止用。 |
| `overlapSamples` | `int` | Y | 隣接チャンクとの重複（sample 数）。 |
| `encodedFormat` | `String?` | N | 符号化形式（例: "pcm16", "opus"）。null なら非圧縮 PCM。[UNKNOWN] 具体的な列挙値。 |
| `inputDigest` | `String?` | N | チャンク対象区間の入力データダイジェスト。 |
| `processingProfile` | `String?` | N | 適用する処理プロファイル識別子。[UNKNOWN] 構造・値域。 |

**契約:**
- SDK は ChunkPlan と対応するファイルを返すのみである。計画の実行（書き込み・送信）はアプリの責務。
- `paddingSamples` と `overlapSamples` は重複コストとして計上する（提案書 §6）。
- `encodedFormat` と `processingProfile` の具体的な値域は [UNKNOWN]。P0 では pcm16 WAV のみを想定。

## 9. パイプライン間インターフェース型（VadSegment / ExternalSegment / AlignedSegment / OverlapInfo / ProcessingMetrics）

本章は Lane 4→5 および Lane 5→アプリのインターフェース型を定義する。これらの型は原音 sample frame index（int64）を時間軸として直接使用し、複数レーンおよびアプリ公開 API に跨るため、`schnee_audio_core` の公開契約に配置する。

**帰属判断の根拠:**
- 依存方向: Core は Dart SDK のみ。ML 型が Core に逆流しない。
- 他パッケージ利用: `schnee_audio_flutter` / `schnee_audio_dsp` が直接参照する可能性はないが、アプリが Alignment 結果や計測メトリクスを消費するために公開 API として必要。
- 時刻正本: sample frame index を直接扱うため、Core の時間軸契約と不可分。
- 第三者 OSS 型露出禁止ルールの対象外: 全て SDK 独自の Dart 型である。

### 9.1 VadSegment

Lane 4（ML）→ Lane 5（Pipeline）の VAD 区間伝達型。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `startSample` | `int` | Y | 原音 sample frame index（開始）。 |
| `endSample` | `int` | Y | 原音 sample frame index（終了、exclusive）。 |
| `confidence` | `double` | Y | VAD 確度スコア（0.0 〜 1.0）。 |
| `isLowConfidence` | `bool` | Y | 閾値未満だが保守的保持対象（OPT-01）の場合 true。 |

**契約:**
- `startSample < endSample`。
- 区間は原音クロック基準。リサンプル後の派生クロックではない。
- `isLowConfidence = true` の区間は Compaction で保持しなければならない（pipeline-and-timemap.md §1.5）。

### 9.2 ExternalSegment

外部 ASR/TTS サービスから与えられる中立型セグメントを SDK 内部で扱うための変換後型。ALIGN-01 入力。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `text` | `String` | Y | 元のテキスト。SDK は修正しない（ALIGN-02）。 |
| `derivedStart` | `int` | Y | 派生音声上の開始 sample index。 |
| `derivedEnd` | `int` | Y | 派生音声上の終了 sample index（exclusive）。 |
| `segmentId` | `String?` | N | 外部サービス固有の ID。 |
| `metadata` | `Map<String, dynamic>` | Y | その他のメタデータ。空 Map を許容。 |

**契約:**
- `derivedStart` / `derivedEnd` は派生音声クロック基準。
- `text` はバイト不変。SDK による正規化・フィルタリング・スペル修正を禁止する。

### 9.3 AlignedSegment

TimeMap を用いて原音時刻へ復元されたセグメント。ALIGN-01/02 出力。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `text` | `String` | Y | 元のテキスト（ExternalSegment.text とバイト一致）。 |
| `sourceStart` | `int` | Y | 復元された原音 sample frame index。 |
| `sourceEnd` | `int` | Y | 復元された原音 sample frame index（exclusive）。 |
| `gapCrossed` | `int` | Y | 跨いだ gap の数。0 ならなし。 |
| `isAmbiguous` | `bool` | Y | gap 跨ぎ等で曖昧な場合 true。 |
| `segmentId` | `String?` | N | ExternalSegment.segmentId を保持。 |
| `metadata` | `Map<String, dynamic>` | Y | ExternalSegment.metadata を保持。 |

**契約:**
- `sourceStart` / `sourceEnd` は原音クロック基準。
- `isAmbiguous = true` の場合、アプリは当該区間の信頼性が低いことを前提に処理しなければならない。
- `gapCrossed > 0` は復元が gap を跨いで行われたことを示す診断情報である。

### 9.4 OverlapInfo

派生音声上で重複するセグメントペアの差分通知型。ALIGN-02。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `earlier` | `ExternalSegment` | Y | 先に開始するセグメント。 |
| `later` | `ExternalSegment` | Y | 後に開始するセグメント。 |
| `overlapStart` | `int` | Y | 重複区間の開始（派生 sample index）。 |
| `overlapEnd` | `int` | Y | 重複区間の終了（派生 sample index、exclusive）。 |
| `type` | `String` | Y | 重複種別: `"partial"`, `"full"`, `"nested"` のいずれか。 |

**契約:**
- 重複はエラーではない。構造化イベントとしてアプリに通知する。
- SDK は重複を「解決」しない。元の推論結果は保持される。
- `type` の具体的な判定ロジックは Lane 5 の実装に委ねる。

### 9.5 ProcessingMetrics

Compaction / Alignment 処理の計測結果型。OPT-03 要件に対応。

| フィールド | 型 | 必須 | 説明 |
|---|---|---|---|
| `processingTime` | `Duration` | Y | 処理にかかった時間。 |
| `inputBytes` | `int` | Y | 入力データのバイト数。 |
| `outputBytes` | `int` | Y | 出力データのバイト数。 |
| `keptDuration` | `Duration` | Y | 保持した音声の総時間。 |
| `removedDuration` | `Duration` | Y | 削除（無音除去）した音声の総時間。 |
| `copyCount` | `int` | Y | バッファコピー発生回数（§4.1 計測メトリクス）。 |

**契約:**
- 計測値は近似値であることを許容する（strict realtime path での精密計測は不要）。
- `keptDuration + removedDuration` は入力音声の総時間と概ね一致するはずである（リサンプルによる伸縮を除く）。

## 10. ClippingInfo の採否判断

**判断:** ClippingInfo は `schnee_audio_dsp` パッケージの内部型とし、Core 契約には含めない。

**理由:** ClippingInfo は DSP 処理（ゲイン適用・PCM 変換）固有の診断情報であり、Core のデータ契約（時間軸・所有権・エラー伝播）とは独立している。strict realtime callback 内では atomic カウンタのみが許可され（dsp-pipeline.md §4.3）、ClippingInfo 構造体の構築自体が non-realtime パスで行われるため、Core レベルでの型定義は不要である。Lane 2 が dsp パッケージ内で定義・管理する。

## 11. AudioFrame.data.length 整合性の強制方法（C-02）

**決定:** コンストラクタでの引数検証と構造化エラー（候補 a）を採用する。

**理由:** Core 契約の原則「未対応形式・破損入力を構造化エラーで拒否する」と整合する。assert（デバッグのみ）ではリリースビルドで不正フレームが下流に伝播するリスクがあり、検証 API の分離は呼び出し忘れを許容するため不適切である。コンストラクタで `data.length == sampleCount * channelCount * bytesPerSample(format.sampleFormat)` を検証し、不一致時は `FormatMismatchError` を投げる。

## 12. 未解決事項

| ID | 項目 | 状態 |
|---|---|---|
| UKN-01 | strict realtime path の静的解析ルール | [UNKNOWN] Dart analyzer plugin または custom lint の検討が必要 |
| UKN-02 | TypedData の具体的なサブタイプ選択基準 | [UNKNOWN] Int16List vs Uint8List の使い分けガイドライン未確定 |
| UKN-03 | Isolate 間通信の具体的なシリアライズ形式 | [UNKNOWN] TransferableTypedData vs SendPort の性能比較が必要 |
| UKN-04 | TimeMap の圧縮・バイナリ永続化形式 | [UNKNOWN] P0 ではメモリ上のみの可能性あり |
| UKN-05 | SpeakerResult / ChunkPlan の詳細契約 | 枠定義済み（Section 8）。未確定フィールドは [UNKNOWN] 維持。Lane 5 が具体化を担当 |

## 13. 変更履歴

### v0.1-draft → v0.2-draft

| 項目 | 変更内容 | 根拠 |
|---|---|---|
| C-01 | `TimeMapEntry` に派生側・原音側のサンプルレート区別を追加。`TimeMap` に `sourceSampleRate`/`derivedSampleRate` フィールド追加。`resamplerDelaySamples` を派生側サンプルレート換算と明確定義。 | dsp-pipeline.md §1.4 との整合。ブロッカー解消。 |
| C-02 | `AudioFrame.data.length` 整合性をコンストラクタ検証 + `FormatMismatchError` で強制すると決定。文書化。 | Lane 6c 指摘への対応。 |
| C-03 | `TimeMap.entries` を不変（unmodifiable）と契約化。コンストラクタでの防御コピー、ゲッターでの unmodifiable view 返却を明記。revision 増加時の新インスタンス生成を義務化。 | ブロッカー解消。 |
| ML エラー型 | `ModelNotPlacedError`（親: SchneeAudioError）、`ModelDigestMismatchError`（親: DataIntegrityError）を追加。公開 API 含め、ログ秘匿注意書きを追加。 | local-ml-pipeline.md §13 提案の採用。 |
| UKN-05 | SpeakerResult / ChunkPlan の契約草案を Section 8 として追加。未確定フィールドは [UNKNOWN] 維持。異モデル Embedding 比較禁止を明記。 | 提案書 §5.1 の反映。枠定義のみ。 |
| ClippingInfo | Core には含めず、dsp パッケージ内部型とすると判断。Section 9 に理由を記録。 | dsp-pipeline.md §4.3 提案の評価結果。 |
| セクション番号 | 旧 Section 8（未解決事項）→ Section 11。SpeakerResult/ChunkPlan が Section 8、ClippingInfo が Section 9、AudioFrame 強制方法が Section 10。 | 追記に伴う再採番。Lane 6c 参照への配慮として変更履歴に対応関係を記載。 |

### v0.2-draft → v0.2-draft rev.2（指摘8対応）

| 項目 | 変更内容 | 根拠 |
|---|---|---|
| 遅延補正契約 | §3.2 に `resamplerDelaySamples` の符号規約（非負）、適用タイミング（一度だけ原則）、エントリ相対復元式、`startPosition` 生値语义を明記。§2.3 に `startPosition` が当該フレームクロックの生値でありフレームレベル遅延補正を禁止する旨を追記。 | audio-reviewer-1 指摘8。二重補正・補正漏れリスクの解消。pipeline-and-timemap.md L199 疑似バグの契約側予防。 |

### v0.2-draft rev.2 → v0.2-draft rev.3（指摘4対応）

| 項目 | 変更内容 | 根拠 |
|---|---|---|
| パイプライン間インターフェース型 | `VadSegment` / `ExternalSegment` / `AlignedSegment` / `OverlapInfo` / `ProcessingMetrics` の 5 型を Core 公開契約に追加（新 Section 9）。帰属判断: Core 配置（依存方向・時刻正本 sample frame index への直接依存・アプリ公開 API 消費のため）。 | audio-reviewer-1 指摘4。pipeline-and-timemap.md §9 提案の採用。Lane 4→5 / Lane 5→アプリの型契約確定。 |
| セクション番号 | 旧 Section 9（ClippingInfo 判断）→ Section 10。旧 Section 10（AudioFrame 強制方法）→ Section 11。旧 Section 11（未解決事項）→ Section 12。旧 Section 12（変更履歴）→ Section 13。 | 新 Section 9 追加に伴う採番変更。旧→新の対応を本表に記録。 |