# P1/P2候補技術の採否調査（2026-12-10）

- 方法: 論文・公式リポジトリ/README/LICENSEの一次確認。
  モバイル実機の負荷証跡はNOT_RUNのため、負荷は原則 `UNKNOWN`。
- SpeexDSPは製品依存から除外済み（再提案なし）。

## 総括

| 項目 | 推奨 | 配置層（案） | 根拠要約 |
|---|---|---|---|
| RNNoise（NS） | **保留**（P1 PoC候補） | FFI（C）/派生ブランチ | BSD-3、48kHz専用・モデル同梱で小さいが現行モデルのモバイル実測なし。下流DER/VAD検証が先 |
| DeepFilterNet系 | **不採用**（製品依存） | — | MIT/Apache-2.0だが最新リリース2023-08-31、Rust/Python構成、公式モバイル一次情報なし |
| WebRTC APMのNS単体 | **不採用**（単体抽出として） | — | BSD-3だがAPM単体の公式モバイルパッケージを確認できず UNKNOWN。抽出ビルド負担が大きい |
| AGC（WebRTC AGC2等） | **不採用**（録音・解析経路） | — | ノイズフロア持ち上げ/ポンピングがVAD・埋め込みに有害。既存の決定論的ゲイン（Pure Dart）で代替可能 |
| AEC（内蔵アルゴリズム） | **不採用** | OS AECは将来PlatformChannel側 | 参照信号と同一クロック同期はネイティブI/O層の責務。OboeはAEC自体を提供しない（I/O抽象化） |
| FFT/STFT公開API | **外部ライブラリ不採用／公開API化は保留** | Pure Dart内部モジュール | 内部radix-2 FFT実装済み。公開API化の需要実証なし。KissFFT/PocketFFTはいずれもFFI依存追加になる |
| Opus/FLAC | **条件付き採用**（P1、保存境界のみ） | PlatformChannel（OSコーデック優先） | Android OS対応を一次確認。iOS対応はUNKNOWN。Opus特許レビューと遅延のTimeMapモデル化が条件 |
| Overlap Detection（powerset系） | **保留**（P2 PoC） | ORT（schnee_audio_ml planned） | segmentation-3.0はMITだがgated配布・10秒チャンク・同時最大2話者制約。実会議DERデータが先 |
| オンライン話者分離 | **不採用**（P1/P2製品機能として） | 遅延付き確定方式を設計対象に | 成熟モバイルOSSなし。Diart/Sortformerは研究/サーバ向け |

## 各論の要点

### Noise Suppression
- RNNoise: 正本はGitLab `xiph/rnnoise`、BSD-3条項（COPYING一次確認）。
  v0.2（2024-04-15）でモデル形式変更、48kHzモノラルRAW前提。
  16kHz解析経路ならリサンプル＋遅延の記録（TimeMap）が必要。
  NSは非破壊方針上「派生ブランチ」としてのみ扱い、原音を正本とする。
- DeepFilterNet: モバイル負荷の公開値はノートPC条件のみで横並び比較不可。
- WebRTC APM NS単体: 公式モバイルパッケージを確認できず `UNKNOWN`。

### AGC / AEC
- AGCは録音・アーカイブ・解析用途では有害な場面が多いため不採用。
  既存の `GainProcessor`＋レベル計測（Pure Dart）で代替可能。
- AECアルゴリズム同梱は不採用。同時再生+録音のユースケースが実証された場合に
  OS AEC有効化（PlatformChannel）＋参照信号契約を条件付きで設計する。

### FFT/STFT
- KissFFT（BSD-3、v131.2.0 2025-10-22）は無正規化契約で少人数保守。
  PocketFFT（BSD-3系）はGitHubがフォークでリリースなし。
- 公開API化はスケーリング規約・遅延契約まで含むコストに対し需要未実証のため保留。
  再検討トリガ: 実機プロファイルでDart FFTがボトルネック、または非2の冪サイズ需要。

### Opus / FLAC（条件付き採用、P1）
- Opus: コードは3条項BSDだが特許グラントに訴訟終了条件あり。法務レビュー必須。
  libopus 1.6.1（2026-01-14）。opusfileは0.12と古くコンテナ層は別評価。
- FLAC: libFLACはBSD様式3条項（GPL部分を持ち込まないこと）。
  FLAC 1.5.0（2025-02-11）、RFC 9639標準化。
- Android OS対応を一次確認（Opus/FLACとも）。iOS対応はUNKNOWN。
- 条件: (1) iOS対応行列の確認 (2) Opus特許レビュー
  (3) デコード遅延/pre-skipのTimeMapモデル化と往復テスト (4) 実機RTF。
  FLAC（可逆）を主、Opus（サイズ優先の派生）を従とする。

### Overlap Detection（保留、P2）
- pyannote segmentation-3.0: MIT表記だがHF gated。10秒チャンク入力、
  同時最大2話者（powerset制約）。契約側の受け皿（`isOverlap`）は先行済みで
  検出器が未調達。実会議DERデータが先に必要。

### オンライン話者分離（不採用、代替設計を保留）
- Diart（MIT、Python/RxPY、HF gated前提）とStreaming Sortformer
  （CC-BY-4.0、GGUF 147MB、最大4話者・英語中心とカード明記）はいずれも
  モバイルSDKの同梱物にならない。Sortformer v2.1のライセンスは法務未確認 `UNKNOWN`。
- 代替: 真のオンライン化ではなく「遅延付き確定（暫定ラベル＋revision更新）」を
  Pure Dart orchestration層で設計する（既存TimeMap/processingRevisionと整合）。

## 量子化・EP比較PoC結果（2026-12-10実測、ホスト）

| 手法 | サイズ | 埋め込みcosine（対fp32） | 判定（whole-graph変換の条件） |
|---|---|---|---|
| FP32（ヘッド除去版） | 27,399,489 B | 基準 | — |
| 動的INT8/QUInt8 | 約7.1MB | 0.47 / 0.45 | **品質FAIL**（変換は成功するが埋め込みが破壊される） |
| 静的INT8（較正付きQOperator） | — | — | **変換FAIL**: quantizerがshape推論不足で失敗（preprocessも Incomplete symbolic shape inference）。品質の評価に到達していない |
| FP16素朴変換 | 13,763,476 B | — | **変換FAIL**: 型不一致でロード不可（masked conv等のCastがfp32期待）。品質の評価に到達していない |
| CoreML EP（fp32） | — | 0.999989 | ホストでCPU比遅い（173ms vs 103ms/run、207ノード中111対応） |

再現手順: `poc/ort_silero_poc/tool/quantization_poc.py`
（入力は `/tmp` の自己exportモデルと較正mel。リポジトリにはモデルを含めない）。
静的INT8/FP16の選択的適用（混合精度）は `UNKNOWN`（未実施）。
NNAPI等のモバイルEPは実機なしのため NOT_RUN。
