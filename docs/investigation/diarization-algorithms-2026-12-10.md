# 話者分離アルゴリズム比較調査（2026-12-10）

- 対象: VADヒステリシス / SCD / Adaptive Segmentation / Overlap Detection /
  AHC / Spectral Clustering / VBx
- 方法: 論文（arXiv・ISCA）および公式GitHubのrawソース・READMEを直接確認。
  条件の異なる公開DER数値の横並び比較は行わない。未確認は `UNKNOWN`。
- 結論の要約: ヒステリシスVADとAHCをPure Dartコアに実装済み（オプション）。
  Spectralは採用見送り。VBxはPLDAペアが揃った場合のみ再検討。Overlap検出は
  セグメンテーションモデル無しでは非対応を既定とする。

## 比較表

| 手法 | 原理 | 精度寄与の公開証拠（同一条件のみ） | 負荷（n=埋め込み数, d=次元） | モバイルPure Dart適性 | 成熟OSS |
|---|---|---|---|---|---|
| VADヒステリシス | onset/offset 2閾値の状態遷移＋min_on/min_off | 単独のDER改善率ベンチは `UNKNOWN`。Silero既定値を確認（下表） | O(1)/フレーム、メモリ不要 | ◎ 状態機械のみ | Silero、pyannote `Binarize` |
| SCD（BIC） | ガウス尤度＋BIC罰則の変化量 | 同一条件ベンチ `UNKNOWN` | 候補数×窓×d²（対角化で線形化可） | △ 行列式・逆行列を自作する必要 | 単体ライブラリ確認できず `UNKNOWN` |
| SCD（NNセグメンテーション） | VAD+変化+重なりを同時予測 | Bredin & Laurent 2021: VBx比で相対DER改善 AMI 17% / DIHARD3 13% / VoxConverse 13%（再セグメンテーション用途。チャネル等の条件は抄録に無く詳細 `UNKNOWN`） | NN推論が支配的 | △ ONNXランタイム前提 | pyannote、sherpa-onnx変換版 |
| 均一ウィンドウ分割 | VAD区間を固定長窓で切る | 単独DER `UNKNOWN` | 窓数に比例 | ◎ 単純・決定的 | x-vector系全般 |
| Overlap検出 | 多ラベルNN / powerset分類 / 分離 | Powerset 2023で9ベンチ改善（抄録に数値なし→定量 `UNKNOWN`） | NN推論＋後処理。同时最大2話者まで（powerset制約） | △ モデル必須。Pure Dartのみでは不可 | pyannote（powerset）、sherpa-onnx |
| AHC | 距離最小クラスタを順次併合、thresholdで停止 | VBx初期化として使用。単独DERの同一条件比較 `UNKNOWN` | 距離行列O(n²d)（キャッシュ前提）、併合走査O(n³)。数百件級はPure Dartで重くなる可能性 | ◎ 実装容易 | pyannote、sherpa-onnx（complete linkage）、BUT VBx |
| Spectral (NJW) | 類似度行列の固有ベクトル→k-means | 話者分離での同一条件DER比較 `UNKNOWN` | 密固有分解O(n³)が支配的 | ✕ Pure Dartに固有ソルバ無し、k未知問題あり | scikit-learn等（ライセンス未検証） |
| VBx | PLDA空間での変分ベイズHMMクラスタリング | Landini 2022抄録で比較手法に優位（oracle VAD条件の数値は下記） | 反復O(n·S·d')、20反復でも小規模では軽い。固有分解は学習時のみ | ○ logsumexp/softmaxのみ。PLDA同梱が前提 | BUT VBx（Apache-2.0）、pyannote内蔵版（MITコード＋要PLDA） |

## VADヒステリシス既定値（実装から検証済）

| 実装 | onset | offset | min_speech | min_silence |
|---|---|---|---|---|
| Silero `get_speech_timestamps` | 0.5 | max(0.5−0.15, 0.01)=0.35 | 250ms | 100ms |
| pyannote `Binarize` ユーティリティ | 既定0.5 | 既定None（=onset） | 既定0.0s | 既定0.0s |
| sherpa-onnx（pyannote seg変換） | モデル内蔵 | モデル内蔵 | 0.3s | 0.5s |

重要: pyannote現行パイプラインは既定では2閾値ヒステリシスを使わない
（powersetセグメンテーション＋単一閾値二値化）。ヒステリシスは
ユーティリティの能力としては存在する。

### SchneeAudioでの実装

`hysteresisSpeechRuns`（`packages/schnee_audio_core/lib/src/compaction/segmentation.dart`）:
onset/offset状態機械＋min_silence隙間充填＋min_speech短区間除去。
時間は原音sample frame indexで保持する（秒floatへの先行変換をしない）。
Silero既定値（16kHz換算: 4000/1600 samples）をハーネスで使用。
単一閾値方式も併存させ、同一フィクスチャでのA/B比較を可能にした
（結果は `docs/validation/e2e-evaluation-2026-12-10.md`）。

## クラスタリング既定値（実装から検証済）

| 実装 | 方式 | threshold |
|---|---|---|
| sherpa-onnx `FastClustering` | complete linkage、距離=1−cos | 0.5（非類似度） |
| pyannote VBx初期化AHC | centroid linkage（ユークリッド、単位正規化後） | 既定0.6（探索0.5–0.8） |
| pyannote VBx | Fa=0.07, Fb=0.8（既定） | — |

### SchneeAudioでの実装

`clusterSpeakersAhc`（`packages/schnee_audio_core/lib/src/alignment/speaker_integration.dart`）:
オフラインAHC。linkage は average / complete / centroid を選択可能。
既存のオンライン統合（`integrateSpeakers`）の契約を継承するが、cannot-linkは
バッチ順序非依存の対称適用であり、UNKNOWN重なりのblockedアイテムは永久に
単独である点でオンライン（逐次・新規クラスタ参加可）と異なる。
曖昧バンドは置かずthresholdで決断する（オフライン側の設計判断）。

## 公開DER値（条件内比較のみ）

### pyannote公式表（2025-09時点、DER%）— 同一表内比較のみ有効

| データセット | legacy 3.1 | community-1 |
|---|---|---|
| AMI (IHM) | 18.8 | 17.0 |
| AMI (SDM) | 22.7 | 19.9 |
| DIHARD 3 (full) | 21.4 | 20.2 |
| VoxConverse (v0.3) | 11.2 | 11.2 |
| CALLHOME (part2) | 28.5 | 26.7 |

（precision-2は有料クラウドサービスのため対象外。表のcollar等プロトコル
詳細はREADMEに明記が無く `UNKNOWN`）

### BUT VBx（全てoracle VAD条件）

CALLHOME Forgiving/Fair/Full = 4.42/14.21/21.77、DIHARD II dev/eval(Full)
= 18.19/18.55、AMI Beamformed dev/eval(Full) = 17.66/20.84。
6aとは条件が異なるため相互比較不可。プロトコル定義差でDERが大きく
変わること自体が「条件なきDER比較は無意味」である証拠として参照する。

### 言えること・言えないこと

- 同一条件で検証可能な優劣は「community-1 > legacy 3.1」のみ。
- VBx vs AHC vs Spectral のDER優劣は同一条件の公開比較が無く `UNKNOWN`。

## 決定と残課題

1. ヒステリシスVAD: 実装済み（オプション）。既定ONにはしない
   （スプライスフィクスチャでは効果中立だったため。実会議での検証が前提）。
2. AHC: 実装済み（オフライン方式として）。オンライン方式と併存し、
   フィクスチャ比較で優位を確認（評価文書参照）。
3. Adaptive Segmentation: 均一窓を既定のまま。埋め込み変化ピークによる
   境界寄せは未実装（効果量 `UNKNOWN`）。
4. Overlap検出: セグメンテーションモデル不在のため非対応を既定とする。
   導入時は「同時最大2話者」制約を明記すること。
5. Spectral: 採用しない（k未知＋Pure Dart固有ソルバの二重コストに対する
   公開根拠が弱い）。
6. VBx: 埋め込みモデルとPLDAのペアが確定した場合のみ再検討。
   既定値（thr 0.6 / Fa 0.07 / Fb 0.8）は出発点に過ぎず、
   日本語・モバイル録音ドメインでの妥当性は `UNKNOWN`。
7. Silero VADのLICENSE表記矛盾（LICENSEファイル=MIT、READMEバッジ=
   CC BY-NC 4.0）は未解決。採用判断はoss-auditorゲート事項として残す。

## 出典（一次情報）

- Silero既定値: https://raw.githubusercontent.com/snakers4/silero-vad/master/src/silero_vad/utils_vad.py
- pyannote: https://raw.githubusercontent.com/pyannote/pyannote-audio/main/src/pyannote/audio/pipelines/speaker_diarization.py
- Bredin & Laurent 2021: https://www.isca-archive.org/interspeech_2021/bredin21_interspeech.html
- Powerset 2023: https://arxiv.org/abs/2310.13025
- VBx: https://arxiv.org/abs/2012.14952
- sherpa-onnx FastClustering: https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/master/sherpa-onnx/csrc/fast-clustering.cc
- BUT VBx結果表: https://raw.githubusercontent.com/BUTSpeechFIT/VBx/master/README.md
- pyannote READMEベンチマーク: https://github.com/pyannote/pyannote-audio
