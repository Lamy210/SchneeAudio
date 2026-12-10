# SchneeAudio Compaction / TimeMap / Alignment / 話者統合 設計書（Lane 5）

- 版: v0.2-draft（設計のみ、実装コードなし）
- 対象: `packages/schnee_audio_core/lib/src/compaction/`, `timeline/`, `alignment/`
- 依存: `schnee_audio_core`（データ契約 v0.2-draft）、`schnee_audio_dsp`（リサンプル）、`schnee_audio_ml`（VAD/Embedding）
- 状態: Pure Dart 部分は実装済み（compaction / chunking / timeline restore / alignment / speaker integration rules、core パッケージ内）。実 VAD/Embedding を使う end-to-end は Lane 4 ゲート待ち
- 作成日: 2026-12-10 JST
- 担当: pipeline-dev (Lane 5)

---

## 0. 前提と制約の再確認

### 0.1 本設計の位置づけ

本書は Lane 5 の設計ドキュメントであり、Compaction（非破壊の無音除去・チャンク分割）、TimeMap 構築、Alignment（外部推論結果の時刻復元）、話者統合（P1 スコープ）のアルゴリズムとデータフローを定義する。実装コードは書かない。

### 0.2 参照文書

| 文書 | 役割 |
|---|---|
| `docs/design/core-contracts.md` (v0.2-draft) | PCM/AudioFrame/TimeMap/CancellationToken/SpeakerResult/ChunkPlan 契約 |
| `packages/schnee_audio_core/lib/src/contracts.dart` | v0.2 スケルトン定義 |
| `docs/design/dsp-pipeline.md` | Lane 2 リサンプル設計、resampler delay |
| `docs/design/local-ml-pipeline.md` | Lane 4 VAD/Embedding 設計 |
| `docs/technical-proposal-v0.1.md` | 提案書 Section 5 OPT/ALIGN/ML-03 |
| `CLAUDE.md` | プロジェクト制約、エージェントチームルール |

### 0.3 絶対制約（違反不可）

- 原音を破壊しない。派生音声と原音の対応は TimeMap で返す。
- 削除した音声を復元できると主張しない。
- VAD は保守的に。低確度・短い相づち・重複発話の疑いを落とさない。
- 外部推論結果の文字修正をしない。元結果を保持し、差分だけ通知する。
- speaker は曖昧時に統合せず `UNKNOWN` を保持する。異モデル Embedding を比較しない。
- 時刻は原音 sample frame index（64bit）で扱い、丸め規則をテストで固定する。
- Core 契約の変更は提案のみ。勝手に変更しない。
- commit / push / branch 変更をしない。

---

## 1. Compaction（非破壊の無音除去・チャンク分割）

### 1.1 OPT-01: VAD 候補区間の受け取り方

Lane 4（local-ml-pipeline.md §1.4）の VAD 出力は以下の形式である:

- **確度スコア:** フレーム/チャンク単位の音声区間確率（0.0 ~ 1.0）
- **区間検出:** 確度が閾値を超えた連続区間を `[start, end)` の半開区間（sample frame index、64bit）で表現
- **低確度区間:** 短い相づち、低確度の区間は保守的に保持（OPT-01 要件）

**Lane 5 での受け取り契約:**

Compaction プロセッサは、Lane 4 から以下の構造体を受け取る（Core 契約に追加提案が必要な場合は Section 9 に記載）:

```
VadSegment {
  int startSample;      // 原音 sample frame index
  int endSample;        // exclusive
  double confidence;    // 0.0 ~ 1.0
  bool isLowConfidence; // 閾値未満だが保守的保持対象
}
```

**保守的保持の具体方針:**

| 条件 | 扱い | 理由 |
|---|---|---|
| `confidence >= threshold` | 発話区間として採用 | 高確度 |
| `confidence < threshold` かつ `duration >= minKeepDuration` | `isLowConfidence = true` で保持 | 短い相づちの可能性（OPT-01） |
| `confidence < threshold` かつ `duration < minKeepDuration` | 除外候補とするが、隣接発話との gap が閾値未満なら保持 | 発話境界の誤認識防止 |
| 重複発話の疑い（VAD 区間内で Embedding 分散大） | 保持し、`SpeakerResult.isOverlap = true` で下流に伝播 | ML-02 要件 |

`threshold` および `minKeepDuration` の具体的数値は [UNKNOWN]（PoC で校正）。既定値を断定しない。

### 1.2 OPT-02: 非破壊の無音除去アルゴリズム

**原則:** 原音バッファは一切変更しない。派生音声は新規バッファにコピーして生成する。

**アルゴリズム概要:**

1. Lane 4 から `List<VadSegment>` を受け取る。
2. 発話区間（`isLowConfidence` を含む）を `derivedStart` 昇順にソート。
3. 隣接する発話区間の gap が `maxSilenceGap`（[UNKNOWN]、PoC で校正）を超える場合、その gap を「削除対象」として記録する。
4. 発話区間に対応する原音サンプルを派生バッファへコピーする。
5. コピーと同時に `TimeMapEntry` を生成する（Section 2 参照）。

**非破壊性の保証:**

- 派生バッファは常に新規確保（owned）とする。原音バッファへの書き込みは行わない。
- 派生バッファの所有権は Compaction プロセッサから下流プロセッサまたはアプリへ移転する。
- 原音バッファが borrowed view の場合でも、Compaction は read-only でアクセスする。

### 1.3 チャンク分割戦略（ChunkPlan 構築）

Core 契約 v0.2 Section 8.2 の ChunkPlan 枠定義に従う。

**構築手順:**

1. **入力:** 長時間録音の全 VAD 区間リスト + 原音フォーマット情報。
2. **目標チャンク長:** アプリから指定された最大チャンク長（秒または sample 数）を受け取る。未指定時はデフォルト値（[UNKNOWN]、PoC で決定）を使用。
3. **分割点の決定:**
   - 目標チャンク長の付近で、最も長い無音区間（gap）を探す。
   - 無音区間の中央を分割点とする。
   - 無音区間が見つからない場合、発話区間の境界で分割する（発話途中での分割は避ける）。
4. **padding と overlap の付与:**
   - `paddingSamples`: チャンク前後にパディングを追加。境界の誤認識防止用。具体的な sample 数は [UNKNOWN]（PoC で校正）。
   - `overlapSamples`: 隣接チャンクとの重複。話者統合（P1）でチャンク跨ぎの ID 整合に使用。具体的な sample 数は [UNKNOWN]。
5. **ChunkPlan 生成:**
   - `sourceSpanStart` / `sourceSpanEnd`: 原音の開始/終了 sample frame index。
   - `paddingSamples` / `overlapSamples`: 上記で決定した値。
   - `encodedFormat`: P0 では `"pcm16"` のみ。null なら非圧縮 PCM。
   - `inputDigest`: チャンク対象区間の SHA-256 hex（Core 契約 §3.2 と整合）。
   - `processingProfile`: [UNKNOWN]（P0 では未使用の可能性あり）。

**SDK の責務範囲:**

- SDK は ChunkPlan と対応する派生音声ファイル（またはバッファ）を返すのみである。
- ファイル書き込み・送信・保存先決定はアプリの責務（Core 契約 §8.2 契約）。

### 1.4 派生音声の生成と TimeMap への記録

派生音声を生成する際、同時に TimeMap を構築する。詳細は Section 2 に委譲するが、Compaction 段階での要点:

- 各発話区間のコピー完了時に `TimeMapEntry` を生成する。
- gap を跨ぐ場合、次のエントリの `gapBefore` に削除された gap の長さ（原音 sample 数）を設定する。
- リサンプルを伴う場合、`resamplerDelaySamples` を反映する（dsp-pipeline.md §1.4 と整合）。
- `inputDigest` は原音全体の digest を記録する。チャンク分割時はチャンク単位の digest も別途記録する。

### 1.5 短い相づち・低確度区間の保守的保持

OPT-01 要件の具体化:

- Lane 4 が `isLowConfidence = true` で通知した区間は、Compaction でも保持する。
- 保持した低確度区間は TimeMap に通常のエントリとして記録する（特別なフラグは不要。`gapBefore` が null なら連続）。
- 低確度区間の保持により派生音声の総時間が増加するが、発話欠落リスクを優先する（提案書 §6「初期既定は保守的な処理」）。
- 低確度区間の除外はアプリ側の判断に委ねる。SDK は情報を提供するのみ。

---

## 2. TimeMap 構築と時刻復元

### 2.1 v0.2 の新フィールド対応

Core 契約 v0.2-draft Section 3.2 で追加されたフィールドの使い方を定義する。

#### sourceSampleRate / derivedSampleRate

- `sourceSampleRate`: 原音のサンプルレート。`TimeMapEntry.sourceStart` / `sourceEnd` / `gapBefore` のクロック基準。
- `derivedSampleRate`: 派生音声のサンプルレート。`TimeMapEntry.derivedStart` / `derivedEnd` のクロック基準。
- リサンプルを行わない場合は両者は同一値となる。
- リサンプルを行う場合、`derivedSampleRate` は DSP パイプラインの出力レートと一致する。

**使用例:**

原音 48kHz → 派生 16kHz のリサンプル後、Compaction で無音除去を行った場合:
- `sourceSampleRate = 48000`
- `derivedSampleRate = 16000`
- `TimeMapEntry.derivedStart/End` は 16kHz 基準の sample index
- `TimeMapEntry.sourceStart/End` は 48kHz 基準の sample index
- 両者の対応は有理数比（この例では 3:1）で計算される

#### resamplerDelaySamples

- **派生側サンプルレート（`derivedSampleRate`）換算**の sample 数で表現する（Core 契約 §3.2 明記）。
- dsp-pipeline.md §1.4 の設計と整合: `speex_resampler_get_output_latency(state)` で取得。
- 反映タイミング: リサンプル処理の完了時、TimeMap 構築前に確定させる。
- 遅延は DSP 段で一度だけ織り込み済みであり、復元時に再減算してはならない（二重補正防止）。復元はエントリ相対の piecewise 変換で行う（Core 契約 §3.2.1 が正）。

**原音レート基準への変換が必要な場合:**

```
delayInSourceSamples = floor(resamplerDelaySamples * sourceSampleRate / derivedSampleRate)
```

有理数比を用い、floor 丸めで統一する（dsp-pipeline.md §1.2 と整合）。

#### entries の不変性保証

Core 契約 v0.2 C-03 により、`TimeMap.entries` は不変（unmodifiable）である。

- コンストラクタは防御コピーを行い、内部リストを `List.unmodifiable` でラップする。
- ゲッターは unmodifiable view を返す。
- 変更が必要な場合は新しい `TimeMap` インスタンスを生成し、`revision` をインクリメントする。
- 外部からの追加・削除・並べ替えは禁止。

### 2.2 TimeMapEntry の生成ルール

**必須条件:**

1. `derivedStart` の昇順にソートされていること。
2. エントリ同士が重複しないこと（`derivedEnd <= next.derivedStart`）。
3. `derivedStart < derivedEnd` かつ `sourceStart < sourceEnd`。
4. gap を跨ぐ場合、次のエントリの `gapBefore` に gap の長さ（原音 sample 数）を設定する。連続なら `gapBefore = null`。

**生成アルゴリズム（Compaction 時）:**

```
derivedPosition = 0  // compaction後座標。遅延はDSP段で織り込み済み（再付与禁止、Core §3.2.1）
for each voiceSegment in sortedVoiceSegments:
    gapLength = voiceSegment.startSample - previousEndSample
    entry = TimeMapEntry(
        derivedStart: derivedPosition,
        derivedEnd: derivedPosition + convertToDerived(voiceSegment.length),
        sourceStart: voiceSegment.startSample,
        sourceEnd: voiceSegment.endSample,
        gapBefore: gapLength > maxSilenceGap ? gapLength : null,
    )
    entries.add(entry)
    derivedPosition = entry.derivedEnd
    previousEndSample = voiceSegment.endSample
```

`convertToDerived(length)` はリサンプル比に基づく変換:
```
convertToDerived(sourceLength) = floor(sourceLength * derivedSampleRate / sourceSampleRate)
```

### 2.3 gap 跨ぎの外部時刻復元

外部から与えられた時刻（ASR の単語時刻等）が gap を跨ぐ場合の扱い:

**方針:** 分割または曖昧（ambiguous）として扱う（Core 契約 §3.1、ALIGN-01 要件）。

**アルゴリズム:**

1. 外部時刻 `[extStart, extEnd)` を派生音声の sample index として受け取る。
2. TimeMap を二分探索し、`extStart` と `extEnd` がそれぞれどのエントリに該当するか特定する。
3. **同一エントリ内:** 線形補間で原音時刻に変換する。
4. **複数エントリに跨がる:**
   - 中間の gap を明示する。
   - 結果を複数の区間に分割するか、`ambiguous = true` フラグを付与する（API 設計は [UNKNOWN]、Core 契約 UKN-05 の具体化時に決定）。
5. **gap 内に完全に含まれる:** 復元不可能。エラーまたは `null` を返す。

### 2.4 revision インクリメントのタイミング

`TimeMap.revision` は以下のタイミングでインクリメントする:

| トリガー | 説明 |
|---|---|
| Compaction の再実行 | VAD 閾値変更等で派生音声を再生成した場合 |
| Alignment の再適用 | 外部推論結果の更新に伴い時刻復元をやり直した場合 |
| 話者統合（P1）の再統合 | ML-03 の再クラスタリングで SpeakerResult が更新された場合 |
| 手動編集 | アプリが派生音声を編集し、TimeMap を更新した場合 |

**契約:**
- revision は単調増加する。減少やリセットは禁止。
- 同一ソースに対する再処理では必ず増加する。
- revision の初期値は 1（初回生成時）。

---

## 3. Alignment（外部推論結果の時刻復元）

### 3.1 ALIGN-01: 中立型セグメント/単語時刻の原音への復元

**入力形式:**

外部 ASR/TTS サービスから返される時刻情報は、SDK 固有の型ではなく中立型（JSON、protobuf、または Dart の Map/List）で受け取る。SDK はこれを以下の内部型に変換する:

```
ExternalSegment {
  String text;           // 元のテキスト（修正しない）
  int derivedStart;      // 派生音声上の開始 sample index
  int derivedEnd;        // exclusive
  String? segmentId;     // 外部サービス固有の ID（オプション）
  Map<String, dynamic> metadata; // その他のメタデータ
}
```

**復元アルゴリズム:**

1. `ExternalSegment.derivedStart/End` を TimeMap に照会し、対応する `sourceStart/End` を取得する。
2. Section 2.3 の gap 跨ぎルールを適用する。
3. 復元結果を `AlignedSegment` として出力する:

```
AlignedSegment {
  String text;           // 元のテキスト（そのまま保持）
  int sourceStart;       // 原音 sample frame index
  int sourceEnd;         // exclusive
  int? gapCrossed;       // 跨いだ gap の数（0 ならなし）
  bool isAmbiguous;      // gap 跨ぎ等で曖昧な場合 true
  String? segmentId;     // 外部 ID を保持
  Map<String, dynamic> metadata; // メタデータ保持
}
```

**文字修正の禁止:**

- `text` フィールドは外部推論結果をそのまま保持する。
- SDK 側でスペル修正、正規化、フィルタリングを行わない（ALIGN-02 要件）。
- 修正が必要な場合はアプリ側の責務とする。

### 3.2 gap を跨ぐ区間の扱い

Section 2.3 で定義したルールに従う。Alignment 固有の追加事項:

- gap を跨ぐ `AlignedSegment` は `gapCrossed > 0` および `isAmbiguous = true` で明示する。
- 跨いだ gap の情報（位置、長さ）をメタデータに含めることで、アプリ側での再処理を可能にする。
- 複数の gap を跨ぐ場合、`gapCrossed` はその数を示す。

### 3.3 ALIGN-02: 重複セグメントの整列、差分通知

**重複の定義:**

派生音声上で `[startA, endA)` と `[startB, endB)` がオーバーラップする場合（`startA < endB && startB < endA`）。

**整列アルゴリズム:**

1. 全 `ExternalSegment` を `derivedStart` 昇順にソートする。
2. 隣接エントリ間でオーバーラップを検出する。
3. オーバーラップが存在する場合:
   - 両方のセグメントを保持する（削除しない）。
   - `OverlapInfo` を生成し、差分として通知する:

```
OverlapInfo {
  ExternalSegment earlier;
  ExternalSegment later;
  int overlapStart;  // derived sample index
  int overlapEnd;    // exclusive
  String type;       // "partial", "full", "nested"
}
```

**差分通知:**

- 重複はエラーではない。構造化イベントとしてアプリに通知する。
- 元の推論結果は保持する。SDK が重複を「解決」しようとしない。
- 重複の解消（どちらを採用するか等）はアプリ側の判断に委ねる。

### 3.4 元の推論結果の保持

**必須ルール（再掲）:**

- 外部推論結果の文字列を SDK 側で修正しない。
- 時刻復元は純粋にマッピング操作であり、コンテンツ変更を伴わない。
- `AlignedSegment.text` は `ExternalSegment.text` とバイト一致することを保証する。
- 差分通知（OverlapInfo 等）はメタデータとして付与するが、元データは不変。

---

## 4. 話者統合（ML-03、P1 条件付き）

### 4.1 P0 スコープ外であることの明記

ML-03（チャンク間話者 ID 統合）および ML-04（ローカル話者分離/Diarization）は **P1 スコープ** である（提案書 §5 機能要件表、CLAUDE.md 機能スコープ）。P0 では実装しない。

本章は P1 設計スケッチ（概要レベル）のみを提供する。P0 実装のブロッカーとはならない。

### 4.2 P1 設計スケッチ: チャンク間話者 ID 統合

**目標:** チャンク分割された長時間録音において、異なるチャンクに属する同一話者の Embedding を統合し、セッション内で一貫した `speakerId` を割り当てる。

**入力:**

- 各チャンクの `List<SpeakerResult>`（Core 契約 §8.1）
- 各 SpeakerResult の Embedding ベクトル（Lane 4 出力）
- ChunkPlan の `overlapSamples` 情報

**アルゴリズム概要:**

1. **初期クラスタリング:** 各チャンク内で Embedding 類似度に基づき暫定 `speakerId` を割り当てる。
2. **チャンク間統合:**
   - 隣接チャンクの overlap 区間で同一話者候補を抽出する。
   - コサイン類似度が閾値（[UNKNOWN]、PoC で校正）以上のペアを must-link とする。
   - cannot-link 制約（§4.3）を適用する。
3. **曖昧時の扱い:** 類似度が閾値付近で不確実な場合、統合せずに新たな `UNKNOWN` 話者として保持する。誤統合を避けることを優先する。
4. **revision 管理:** 再統合時には `SpeakerResult.processingRevision` をインクリメントし、過去の結果を上書きせずに追跡可能にする。

### 4.3 Lane 4 の cannot-link 制約との整合

local-ml-pipeline.md §7.2 で定義された cannot-link 制約を尊重する:

- **時間的に重複する区間ペア** は同一話者ではあり得ないため、cannot-link 制約を張る。
- `SpeakerResult.isOverlap = true` の区間は、他の同時発話区間と cannot-link 関係にある。
- cannot-link 制約に違反する統合は禁止する。類似度が閾値を超えていても、cannot-link が優先される。

### 4.4 UNKNOWN 保持の方針

- 短時間・雑音・同時発話では `speakerId = "UNKNOWN"` とする（ML-02 要件）。
- `UNKNOWN` は有効な結果状態であり、エラーではない。
- 無理な確定（低い類似度での強制統合）は行わない。
- セッションを跨ぐ恒久話者 ID は初期対象外（session-scoped のみ）。

---

## 5. データフローと Isolate モデル

### 5.1 Lane 2/3/4 からの入力受け取り

```
[Lane 3: Recording Isolate]
    | (owned buffer copy via BoundedQueue)
    v
[Lane 2: DSP Worker Isolate]
    | (リサンプル・PCM変換後の AudioFrame)
    v
[Lane 4: ML Worker Isolate]
    | (VAD 区間リスト + Embedding)
    v
[Lane 5: Pipeline Worker Isolate]
    | (Compaction → TimeMap → Alignment)
    v
[メイン Isolate / アプリ]
```

**入力形式:**

- Lane 2 からは `AudioFrame`（owned、リサンプル済み）を受け取る。
- Lane 4 からは `List<VadSegment>` および `List<SpeakerResult>` を受け取る。
- 外部 ASR 結果（Alignment 用）はメイン Isolate から非同期的に投入される。

### 5.2 Compaction → TimeMap 構築 → Alignment の処理グラフ

**直列チェーン構成（Core 契約 §6.2）:**

```
VadSegmentReceiver → CompactionProcessor → TimeMapBuilder → AlignmentProcessor
```

各ノードは `AudioProcessor` インターフェースを実装する（または専用のインターフェースを定義する。Core 契約への追加提案が必要かは Section 9 で検討）。

**処理順序:**

1. **VadSegmentReceiver:** Lane 4 からの VAD 区間リストをバッファリングし、Compaction に渡す。
2. **CompactionProcessor:** 無音除去・チャンク分割を実行し、派生音声 + TimeMapEntry リストを出力する。
3. **TimeMapBuilder:** TimeMapEntry リストから `TimeMap` インスタンスを構築する。resamplerDelaySamples、inputDigest、revision を設定する。
4. **AlignmentProcessor:** 外部推論結果を受け取り、TimeMap を用いて原音時刻へ復元する。重複検出・差分通知も行う。

### 5.3 Worker Isolate での実行想定

- Lane 5 の処理は CPU 集約的ではないが、UI ブロックを避けるため Worker Isolate で実行する。
- ML Worker Isolate（Lane 4）とは別の Isolate とする。ML 推論の遅延が Compaction/Alignment に影響しないようにする。
- Isolate 間通信は `TransferableTypedData` または `SendPort` を使用する（Core 契約 UKN-03、性能比較は PoC で実施）。

### 5.4 バッファ所有権の移転（borrowed → owned）

| フェーズ | 所有権 | 説明 |
|---|---|---|
| Lane 4 VAD 出力 | owned | VAD 結果は新規リストとして生成 |
| Compaction 入力 | owned | Lane 4 から移転 |
| 派生音声バッファ | owned (new) | Compaction が新規確保。原音は read-only |
| TimeMap | owned (immutable) | 構築後は不変 |
| Alignment 入力 | owned | 外部結果のコピーまたは移転 |
| AlignedSegment 出力 | owned | アプリへ返す |

**コピー回数計測:**

- Core 契約 §4.1 に従い、バッファコピー発生回数をメトリクスとして記録する。
- Compaction での派生音声生成は必然的にコピーが発生する（非破壊の代償）。
- 理想: 原音 → 派生音声の 1 回コピーのみ。TimeMap/Alignment はメタデータ操作のためコピーなし。

---

## 6. エラー処理

### 6.1 FormatMismatchError の発生条件

| 条件 | エラー |
|---|---|
| Compaction 入力の AudioFrame.format が期待フォーマットと不一致 | `FormatMismatchError` |
| TimeMap の sourceSampleRate と入力 AudioFrame の sampleRate が不一致 | `FormatMismatchError` |
| Alignment 入力の derivedStart/End が派生音声の範囲外 | `FormatMismatchError` |
| ChunkPlan の encodedFormat が未対応形式 | `FormatMismatchError` |

### 6.2 DataIntegrityError の発生条件

| 条件 | エラー |
|---|---|
| TimeMap.inputDigest と実際の入力データ digest が不一致 | `DataIntegrityError` |
| ChunkPlan.inputDigest とチャンクデータの digest が不一致 | `DataIntegrityError` |
| TimeMap.entries の不変性が侵害された（内部バグ） | `DataIntegrityError` |

### 6.3 TimeMap の inputDigest 不一致時の挙動

- `DataIntegrityError` を投げ、処理を中断する。
- 部分結果の出力は行わない（all-or-nothing）。
- エラーには期待 digest と実測 digest の先頭 N 桁を含める（NFR-08 ログ秘匿に配慮）。
- アプリ側で再処理またはスキップを判断する。

### 6.4 gap イベントの伝播

- gap の検出自体はエラーではない。TimeMap に記録される正常な情報である。
- gap を跨ぐ時刻復元が失敗した場合（Section 2.3）、`AlignedSegment.isAmbiguous = true` で通知する。
- gap による発話欠落（録音キュー飽和等）は `BufferOverflowError` + gap イベントとして別途伝播する（提案書 §8 障害モード表）。

---

## 7. 提案書 v0.1 との差分・矛盾・要件漏れ

### 7.1 差分

| 項目 | 提案書 v0.1 | 本設計書 | 差分の理由 |
|---|---|---|---|
| VAD 出力形式 | 「候補区間生成」とのみ記載 | `VadSegment` 構造体を定義 | Lane 4 とのインターフェース具体化 |
| ChunkPlan 構築手順 | 「source span、padding/overlap」と概要のみ | 分割点決定アルゴリズムを定義 | 実装可能性の確保 |
| Alignment 入力形式 | 「中立型」とのみ記載 | `ExternalSegment` 内部型を定義 | 型安全性の確保 |
| 話者統合 | P1 と明記 | P1 設計スケッチのみ提供 | スコープ遵守 |

### 7.2 矛盾

- 現時点で提案書 v0.1 との直接的な矛盾は発見していない。
- 提案書 §5.1 データ契約の「TimeMap は piecewise mapping、削除区間、resampler delay、gap、revision、入力 digest を保持」は、Core 契約 v0.2 および本設計書と整合している。

### 7.3 要件漏れ

| 項目 | 提案書 v0.1 | 本設計書の扱い | 備考 |
|---|---|---|---|
| OPT-03 計測 | 「処理時間、byte 数、保持・除外時間を計測」 | Section 5.4 でコピー回数計測を定義。処理時間・byte 数の具体的計測方法は [UNKNOWN] | Core 契約に計測 API の枠が必要か検討 |
| ALIGN-02 差分通知の形式 | 「差分通知」とのみ記載 | `OverlapInfo` 構造体を提案 | Core 契約への追加提案が必要か Section 9 で検討 |
| NFR-05 TimeMap 精度 | 「合成 fixture 上で規定丸め後 sample 一致」 | Section 2.2 で丸め規則（floor）を固定。テスト fixture の具体設計は実装時に行う | dsp-pipeline.md §1.2 と整合 |

---

## 8. 未決事項

| ID | 項目 | 状態 | 備考 |
|---|---|---|---|
| PIPE-UKN-01 | VAD 確度閾値（threshold）の最適値 | [UNKNOWN] | Lane 4 ML-UKN-06 と連動。PoC で校正 |
| PIPE-UKN-02 | 低確度区間の最小保持長（minKeepDuration） | [UNKNOWN] | 何 ms 以上を保持するか。言語・用途依存 |
| PIPE-UKN-03 | 無音削除の最大 gap 閾値（maxSilenceGap） | [UNKNOWN] | これ以上の gap を削除対象とするか |
| PIPE-UKN-04 | ChunkPlan のデフォルトチャンク長 | [UNKNOWN] | アプリ未指定時のフォールバック値 |
| PIPE-UKN-05 | paddingSamples / overlapSamples の最適値 | [UNKNOWN] | 境界誤認識率と重複コストのトレードオフ |
| PIPE-UKN-06 | Alignment API の戻り値型（分割 vs ambiguous フラグ） | [UNKNOWN] | Core 契約 UKN-05 の具体化時に決定 |
| PIPE-UKN-07 | OverlapInfo の Core 契約への追加要否 | [UNKNOWN] | Lane 1 への提案事項として検討 |
| PIPE-UKN-08 | Compaction/Alignment プロセッサの AudioProcessor 適合性 | [UNKNOWN] | 既存インターフェースで十分か、専用 IF が必要か |
| PIPE-UKN-09 | Isolate 間通信の TransferableTypedData vs SendPort 性能 | [UNKNOWN] | Core UKN-03、DSP-UKN-04、ML-UKN-09 と共通 |
| PIPE-UKN-10 | 話者統合のコサイン類似度閾値（P1） | [UNKNOWN] | ML-UKN-07 と同一。PoC で校正 |
| PIPE-UKN-11 | Compaction の RTF / RSS 実測値 | [UNKNOWN] | 実機ベンチマーク後に記録 |
| PIPE-UKN-12 | Alignment の処理時間（外部結果サイズ依存） | [UNKNOWN] | 大量セグメント時の性能を確認 |
| PIPE-UKN-13 | TimeMap のバイナリ永続化形式 | [UNKNOWN] | Core UKN-04 と同一。P0 ではメモリ上のみの可能性 |
| PIPE-UKN-14 | strict realtime path の静的解析ルール | [UNKNOWN] | Core UKN-01 と同一 |

---

## 9. Core 契約への追加提案（Lane 1 への依頼事項）

> 追補（2026-12-10）: 本章の提案型（VadSegment / ExternalSegment / AlignedSegment / OverlapInfo / ProcessingMetrics）は Core 契約 §9 として採用・実装済み。本章は提案経緯の記録として残置する。

本設計書を作成する過程で、Core 契約に以下の追加・明確化が必要と判明した。Core 契約の変更は core-dev の担当であるため、提案として記録する。

### 9.1 VadSegment 型の追加提案

Lane 4 → Lane 5 のインターフェースとして、`VadSegment` 構造体を Core 契約（または `schnee_audio_ml` の公開 API）に定義する必要がある。

**提案:**

```
VadSegment {
  int startSample;      // 原音 sample frame index
  int endSample;        // exclusive
  double confidence;    // 0.0 ~ 1.0
  bool isLowConfidence; // 保守的保持対象
}
```

**配置候補:**
- `schnee_audio_core`: Lane 4/5 間の契約型として
- `schnee_audio_ml`: VAD 出力型として

**判断材料:** VadSegment は ML 固有の型であるため、`schnee_audio_ml` に配置し、Lane 5 は `schnee_audio_ml` に依存する方が適切かもしれない。ただし、Lane 5 が ML パッケージ全体に依存することを避けるため、Core に最小型を置く選択肢もある。[UNKNOWN] Lane 1 と協議が必要。

### 9.2 ExternalSegment / AlignedSegment / OverlapInfo 型の追加提案

Alignment 機能のための型定義。これらは `schnee_audio_core` に配置すべきか、Lane 5 固有のパッケージに閉じるべきか判断が必要。

**提案:**

- `ExternalSegment`: Alignment 入力型。中立型からの変換結果。
- `AlignedSegment`: Alignment 出力型。原音時刻復元済み。
- `OverlapInfo`: 重複セグメントの差分通知型。

**配置候補:**
- Core 契約に追加: 他 Lane やアプリがこれらの型を参照する場合
- Lane 5 固有: Alignment が Lane 5 のみで使用される場合

**判断:** ALIGN-01/02 は P0 要件であり、アプリが Alignment 結果を直接受け取るため、公開 API に含める必要がある。Core 契約への追加を提案する。

### 9.3 計測 API の枠

OPT-03 要件（処理時間、byte 数、保持・除外時間の計測）を満たすため、Compaction/Alignment の計測結果を返す API が必要。

**提案:**

```
ProcessingMetrics {
  Duration processingTime;
  int inputBytes;
  int outputBytes;
  Duration keptDuration;
  Duration removedDuration;
  int copyCount;
}
```

Core 契約に追加するか、Lane 5 の戻り値の一部とするか検討が必要。

---

*本設計書は 2026-12-10 時点の Core 契約 v0.2-draft および各 Lane 設計書に基づく。実装開始前に Core 契約の確定版と照合すること。commit / push / branch 変更は行わない。*
"}}]}