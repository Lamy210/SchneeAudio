# SchneeAudio ベンチマーク計画

- 版: v0.2-draft
- 作成日: 2026-12-10
- 担当: Lane 6c（検証・ベンチマーク・セキュリティ試験計画）
- 状態: Draft / PoC承認待ち
- 依存: `docs/technical-proposal-v0.1.md` Section 5, 6, 7 / `docs/design/core-contracts.md`

---

## 1. NFR測定マトリクス

各NFRについて「測定対象 / 測定手順 / 固定変数 / 記録項目 / 合否閾値 / 閾値の根拠」を定義する。
**注意:** 以下の閾値はすべて提案書v0.1に基づく暫定目標であり、PoCで校正する。実測値ではない。

| ID | 測定対象 | 測定手順 | 固定変数 | 記録項目 | 合否閾値（暫定） | 根拠 |
|---|---|---|---|---|---|---|
| NFR-01 | 録音連続性 | 実機で3時間連続録音し、AudioFrameの欠落数をカウント。割り込み時はイベント発火を確認 | 端末、OS、マイク入力、sampleRate=16kHz, channelCount=1, pcmInt16 | 欠落frame数、割り込み回数、gap長 | 通常動作: 欠落0。割り込み時: 欠落と理由を記録 | 提案 (Section 7) |
| NFR-02 | メモリ使用量 | SDK初期化前(baseline)と処理中のRSS差分を計測。basic(DSPのみ)とAI(VAD+Embedding)で分離 | 端末、入力音声、処理パイプライン構成 | SDK追加ピークRSS(MB)、baseline RSS、GC頻度 | basic <=32MB、AI <=150MB | 提案 (Section 7) |
| NFR-03 | 処理性能(RTF) | 処理に要したwall time / 入力音声のduration を算出。モデル別に個別計測 | 端末、入力fixture、モデルバージョン | RTF(無次元)、処理時間(ms)、入力長(s) | 基本DSP RTF<=0.1、VAD RTF<=0.2。持続処理RTF<1 | 提案 (Section 7) |
| NFR-04 | UI応答性 | Flutter frame rendering timeのp95をSDK組み込み前後で比較 | 端末、UIシナリオ、Isolate構成 | frame遅延p95(ms)、jank frame率 | Baseline比で有意な悪化なし | 提案 (Section 7)。閾値未確定 [UNKNOWN] |
| NFR-05 | TimeMap精度 | 合成fixture上でTimeMap復元後のsample index一致を検証 | 合成信号、リサンプル比、丸め規則 | sample誤差(max/mean) | 規定丸め後sample一致(誤差0) | 提案 (Section 7) |
| NFR-06 | 音声最適化品質 | 評価セットで前処理あり/なしのCER/DERを比較 | 評価fixture、ASR/Diarizationエンジン | CER(%)、DER(%)、会議別集計、信頼区間 | CER悪化<=1絶対ポイント、DER悪化<=2絶対ポイント | 提案 (Section 7) |
| NFR-07 | 費用代替指標 | 無音除去前後の処理時間(byte)を比較 | 評価fixture、圧縮設定 | 処理時間削減率(%)、byte削減率(%) | 処理時間20%以上削減(P0)、PCM16 16kHz基準byte 70%以上削減(P1) | 提案 (Section 7)。分母定義はSection 7参照 |
| NFR-08 | セキュリティ | ネットワーク権限無しビルドでの動作確認、パケットキャプチャ | 端末、ネットワーク環境 | 外部通信件数、permission拒否時の挙動 | SDK起因外部通信0件 | 提案 (Section 7) |
| NFR-09 | 発熱・電力 | 30分/3時間連続テストで温度・サーマル状態・電力を測定 | 端末、室温、充電状態、画面輝度 | 温度(℃)、サーマルスロットリング発生有無、消費電力(mW) | 録音のみとの差分が閾値内(PoCで確定) | 提案 (Section 7)。閾値 [UNKNOWN] |
| NFR-10 | 再利用性 | 録音アプリと音声最適化アプリの2例でcoreを再利用 | パッケージ構成 | ビルド成功可否、サービス固有依存の有無 | サービス固有依存なしでビルド成功 | 提案 (Section 7) |
| NFR-11 | 配布サイズ | Android/iOS実機ビルドのAPK/IPAサイズ増分を計測 | ビルド種別(AOT release)、ABI | バイナリ増分(MB)、SBOM生成可否 | SBOM/LICENSE通知生成可能、不要ML依存なし | 提案 (Section 7) |

---

## 2. 実験系列 B0〜B5 の定義

提案書 Section 7 の実験計画に従い、変数を一つずつ追加する。固定fixtureを使用する。

| 系列 | 構成 | 比較対象 | 測定指標 |
|---|---|---|---|
| B0 | 原音 + 既存OSS直接利用 | ベースライン | CER, DER, RTF, RSS, byte, 処理時間 |
| B1 | B0 + SDK(core/dsp/ml)経由 | B0との差分 | オーバーヘッド、API整合性 |
| B2 | B1 + リサンプル・圧縮 | B1との差分 | byte削減率、エイリアシング、モデル要求形式適合 |
| B3 | B2 + VAD + compaction | B2との差分 | 処理時間削減率、発話欠落率、CER/DER変化 |
| B4 | B3 + Embeddingによる話者ID統合 | B3との差分 | 誤統合率、誤分割率、DER/JER |
| B5 | B4 + 負荷制御(低メモリ設定等) | B4との差分 | スロットリング時の品質低下、録音継続性 |

### 交絡因子の統制手順

| 因子 | 統制方法 |
|---|---|
| 端末温度 | 各系列実行前に端末を室温(22±3℃)で5分以上待機。サーマルスロットリング検知時はクールダウン後に再実行 |
| 空きメモリ | 測定前にバックグラウンドアプリを終了。`adb shell dumpsys meminfo` または Xcode Instruments で開始時RSSを記録 |
| OSスケジューラ | 同一端末・同一OSバージョンで統一。CPU governor は performance モード固定(Android: `adb shell "echo performance > /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor"`) |
| サーマルスロットリング | `/sys/class/thermal/` の監視またはOS APIで検知。スロットリング発生時は該当runを破棄し、クールダウン後に再実行 |
| バッテリー残量 | 全測定で50%以上を維持。充電ケーブル接続の有無を統一し記録 |

---

## 3. 指標の定義式と測定境界

### 3.1 RTF (Real-Time Factor)

```
RTF = T_processing / T_audio
```

- `T_processing`: `process()` 呼び出しからFuture完了までの wall clock time（ミリ秒）。キュー待ち時間は含めない。
- `T_audio`: 入力 AudioFrame の `sampleCount / format.sampleRate`（秒）。
- 測定境界: Dart側の `AudioProcessor.process()` の開始〜終了。Native FFI呼び出しの内部時間は含む。

### 3.2 RSS (Resident Set Size)

```
Delta_RSS = RSS_peak_during_processing - RSS_baseline
```

- `RSS_baseline` 採取タイミング:
  - Android: `Activity.onCreate()` 完了後、SDK初期化前の `adb shell dumpsys meminfo <package>` の PSS/RSS。
  - iOS: Xcode Instruments の Memory Report で、SDK初期化前の "Memory Use" 値。
- `RSS_peak`: 処理ループ中の最大値。
- **プラットフォーム差異:** Android は PSS (Proportional Set Size) が実質的な指標。iOS は "Physical Footprint" または "Memory Use"。**両OSで同一のRSS定義は存在しないため、比較時は取得指標名を明記する。**
- 取得不能な指標: Dart VM 内の Isolate 別ヒープ使用量は標準APIで取得不可 [UNKNOWN]。代替として `ProcessInfo.currentRss` 相当のPlatform Channel経由取得を検討。

### 3.3 電力

- Android: `BatteryManager` API または外部電力計（Monsoon等）。
- iOS: Xcode Energy Log または Instruments Energy Gauge。
- 定義式: `E_sdk = E_total - E_idle_baseline`（mW平均）。
- 測定境界: 録音開始から停止までの区間。

### 3.4 byte数

- 入力byte: `AudioFrame.data.lengthInBytes` の累積。
- 出力byte: 保存ファイルサイズまたは圧縮後ストリームの累積byte。
- NFR-07のbyte削減は PCM16 16kHz mono を基準とした圧縮後の比率。

### 3.5 処理時間

- wall clock time。`Stopwatch.elapsedMilliseconds` で計測。
- NFR-07の「処理時間20%削減」の分母は B0（原音そのままを外部処理に渡した場合の総処理時間）とする。

### 3.6 NFR-07 の分母定義（重要）

**時間課金削減とbyte削減は異なる指標であり、混同してはならない。**

| 指標 | 分母 | 分子 | 単位 |
|---|---|---|---|
| 処理時間削減率 | B0の外部処理総時間(発話保持前提) | B0時間 - B3時間 | % |
| byte削減率(P1) | PCM16 16kHz mono のraw byte数 | raw byte - 圧縮後byte | % |

- 「発話保持を前提に、無音の多い評価群で処理時間20%以上削減」: 分母は原音60分のうち発話を保持した状態で外部ASR等に渡す場合の処理時間。無音18分除去+padding 2分追加=44分の場合、削減率は (60-44)/60 = 26.7%（提案書の例）。
- 「PCM16 16kHz基準の圧縮byte削減は70%以上をP1目標」: 分母は非圧縮PCM16のbyte数。Opus/FLAC適用後のbyte数と比較。

---

## 4. DER / JER / CER の評価条件

条件を書かない数値目標は無効として扱う。以下を必ず併記する。

| 指標 | 定義 | 評価条件 |
|---|---|---|
| DER | Diarization Error Rate | 主条件: collar=0（pyannote意味論ではcollarは総幅。文献の「±0.25秒」=総幅0.5秒と混同しないこと）、skip_overlap=False（重複を採点対象に含める）、UNKNOWN=drop。感度分析としてcollar総幅0.25sを併記可。話者数層別(2/4/8/10/15/20人) |
| JER | Jaccard Error Rate | DERと同一条件。話者ごとのJaccard index平均 |
| CER | Character Error Rate | 日本語文字ベース。句読点の扱いを統一 |

### 信頼区間の算出法

- 会議(セッション)単位の bootstrap resampling（B=1000回以上）で95%信頼区間を算出。
- 各会議を1サンプルとし、CER/DERを計算。正規分布を仮定せずパーセンタイル法を使用。
- 試験データと閾値調整データを分離する（Section 7参照）。

---

## 5. 話者数層別設計と上限超過の扱い

### 5.1 層別設計

| 話者数 | fixture要件 | 特記事項 |
|---|---|---|
| 2人 | 基本対話。短い相づち含む | ベースライン |
| 4人 | 会議体。重複発話あり | P0主要ターゲット |
| 8人 | 中規模会議。遠距離話者含む | |
| 10人 | 大規模会議 | |
| 15人 | 外部モデルの対応上限付近 | |
| 20人 | 外部モデルの上限超過の可能性 | 既知限界として記録 |

### 5.2 外部モデルの話者数上限を超える場合の扱い

提案書 Section 6 に記載の通り、「話者数上限のある外部モデルに対し、チャンク間のID統合だけでは上限を超える同一区間の話者混同を解消できない」。

- 外部ASR/Diarizationモデルが宣言する話者数上限（例: pyannote 20人等）を超える入力に対して、SDKのEmbedding + 話者ID統合は**補助的**に機能するが、**同一時刻に発話している人数がモデル上限を超えている場合は原理的に分離不可能**。
- この場合、SDKは `SpeakerResult.confidence = null`（不明）または `UNKNOWN` 話者IDを返し、誤った統合を行わない。
- チャンク跨ぎのID統合（B4）は、**異なる時刻の話者を正しく紐付ける**ための機構であり、同時発話者の分離能力を拡張するものではない。この限界をドキュメントに明記する。

---

## 6. 最低性能端末の選定条件

| 項目 | 条件 |
|---|---|
| CPU | ARM64, 4コア以上 |
| RAM | 3GB |
| OS | Android 11 (API 30) 以降 |
| ストレージ | 空き容量 1GB 以上 |

- 具体的な機種名はPoC段階で確定する [UNKNOWN]。
- **実機未確保時の手順:** 該当端末が確保できない場合は `BLOCKED` を宣言し、manager に報告する。エミュレータでの代替測定は参考値としてのみ記録し、PASS判定には使用しない。

---

## 7. Core契約 v0.2-draft への対応状況

以下は Core 契約 v0.2-draft（`core-contracts.md` Section 12 変更履歴）の対応状況を整理する。C-01〜C-03 は解決方針定義済みであり、実装完了後に最終検証を行う。C-04/C-05 は引き続き未解決。

| ID | 事項 | 状態 | 内容 |
|---|---|---|---|
| C-01 | `TimeMapEntry` の sample rate 区別 | **解決済み（v0.2-draft）** | `TimeMap` に `sourceSampleRate` / `derivedSampleRate` 追加。`derivedStart/End` は派生側レート、`sourceStart/End/gapBefore` は原音側レート。`resamplerDelaySamples` は `derivedSampleRate` 換算と明確定義。NFR-05 のリサンプル経路検証手順は test-strategy-and-fixtures.md Section 4.2 に記載。**実装完了後に最終検証が必要** |
| C-02 | `AudioFrame.data.length` の強制 | **解決済み（v0.2-draft）** | コンストラクタでの引数検証 + `FormatMismatchError` 投球を採用（core-contracts.md §10）。`contracts.dart` の factory コンストラクタで `data.lengthInBytes != expectedLength` を検証。**実装完了後に最終検証が必要** |
| C-03 | `TimeMap.entries` の不変性 | **解決済み（v0.2-draft）** | コンストラクタで防御コピー（`List.unmodifiable`）、ゲッターで unmodifiable view 返却。revision 増加時は新インスタンス生成を義務化（core-contracts.md §3.2）。**実装完了後に最終検証が必要** |
| C-04 | strict realtime path の静的解析ルール | **未解決 [UNKNOWN]** | UKN-01: custom lint / analyzer plugin 検討中。違反検出は現状コードレビュー依存 |
| C-05 | Isolate転送形式未比較 | **未解決 [UNKNOWN]** | UKN-03: `TransferableTypedData` vs `SendPort` の性能比較。PoCで実施 |

---

*本書は設計文書であり、実装コード・CIファイル・ベンチマークharnessを含まない。*
