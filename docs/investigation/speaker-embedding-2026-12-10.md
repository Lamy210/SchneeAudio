# 話者Embedding代替モデルと話者分離パイプライン（2026-12-10）

- 方法: HF/GitHub API・公式README/LICENSE・データセット公式ページの直接取得。本書は採用を承認しない（「PASS（条件付）」は証跡ゲートの表現であり、同梱の最終判断は人間の法務承認を要する）。

## 1. WeSpeaker ライセンス問題の整理

WeSpeaker の原則は「重みは対応データセットのライセンスに従う（例: VoxCeleb学習モデルは CC-BY-4.0）」、コードは Apache-2.0。HFカード表示は checkpoint 毎に混在し（`apache-2.0` と `cc-by-4.0`）、提供者への照会 Issue #471 は open・回答0件（2026-12-10時点）。

| 群 | 判定 | 根拠 |
|---|---|---|
| VoxCeleb系 LM版（HF表示 cc-by-4.0: resnet34-LM / resnet293-LM / ecapa-tdnn512-LM） | **PASS（条件付）** | docs原則とHF表示が一致。条件: 帰属表示、VoxCeleb公式の "for research purposes" 文言の扱い、Issue #471 未回答 |
| VoxCeleb系（HF表示 apache-2.0 の群） | **UNKNOWN** | 商用可否の方向は許容側一致だが、正確な条項（帰属方法等）が一意に定まらない。Apache表示を「帰属不要」の根拠にしない。運用するなら全て CC-BY-4.0 前提（帰属必須） |
| CNCeleb系（HF表示 apache-2.0） | **FAIL** | CNCeleb公式は商用利用不可を明示。docs原則に従えば商用不可でありHF表示と正面衝突 |
| VoxBlink2系 | **FAIL** | 公式がモデルも CC BY-NC-SA 4.0・商用不可と明示 |

運用方針（提案）: WeSpeaker は凍結。VoxCeleb系を使う場合は CC-BY-4.0 前提で扱い、CNCeleb/VoxBlink2系は除外。提供者回答があるまで人間承認なしに同梱しない。

## 2. 代替Embedding候補

| 候補 | コードLIC | 重みLIC | ONNX入手 | サイズ | 備考 |
|---|---|---|---|---|---|
| SpeechBrain ECAPA-TDNN (`spkrec-ecapa-voxceleb`) | Apache-2.0 | Apache-2.0（単一明示、矛盾なし） | 公式ONNXなし。自前exportが必要（STFT困難がIssue化） | ckpt 約83MB（FP16約42MBの報告あり） | ライセンス明確さは最上位。192次元、16kHzモノラル |
| NVIDIA TitaNet-Small | Apache-2.0 (NeMo) | NGCカードでNeMoライセンス参照を明示 | sherpa変換ONNX公開（約40MB）。自前exportが望ましい | 約36〜40MB | ARM公式ブログでオンデバイス変換実績。Large版HFカード（cc-by-4.0表示）とは variant 間不一致があるため Small は NGC を正とする |
| 3D-Speaker CAM++ | Apache-2.0 | 表示はApache-2.0だが学習データ構成が非開示 | sherpa変換ONNX公開（約28MB） | 約28MB | **UNKNOWN**（禁止データ由来を排除できない）。repo継続性もFAILのため評価専用 |
| pyannote/embedding | MIT | MIT明示 | 公式ONNXなし。gated取得 | 約96MB | EERが他候補に劣り、gated取得が運用と衝突。劣後 |

PoC優先度（ライセンス×入手性×サイズ×実績）: 1) TitaNet-Small の自前export＋parity検証、2) SpeechBrain ECAPA のexport検証、3) 3D-Speaker CAM++ は評価専用、4) pyannote/embedding は対象外でよい。いずれも ARM64 実機RTF/RSS・精度一致は **NOT_RUN**。

## 3. 話者分離パイプライン（pyannote 不使用）

```
原音 → [DSP] 16kHz mono float32（resampler delayをTimeMapへ）
     → [VAD] Silero（保守的保持、VadSegment）
     → [自前] VADラン内を一様窓で分割（+ラン境界/無音最小点）
     → [Embedding] 候補ONNXをORT実行（modelId・次元・正規化を記録）
     → [Lane5] integrateSpeakers（cannot-link／曖昧時UNKNOWN、異モデル比較禁止）
     → overlap疑いは isOverlap=true + UNKNOWN（分離しない）
     → [Lane5] 隣接マージ＋TimeMapで原音時計へ復元
```

段ごとの要点:

- **セグメンテーション（自前）**: 既存設計に相当段がないため新規。VADラン内を最小信頼長（[UNKNOWN]、PoC校正）の窓で分割し、短い末尾は前区間に吸収。話者変化点検出モデルは初版に入れない。窓内変化と重複発話は分離できず、DERのmissとして定量化して開示する。
- **Embedding**: 入出力契約（波形/mel、frontend含有）をモデル毎に固定し、参照実装との一致をPoCで検証。短区間・低SNRはembeddingを作らずUNKNOWN送り。
- **クラスタリング**: 既存Pure Dart `integrateSpeakers` を再利用する（逐次greedy、代表は初出固定、cannot-link優先、曖昧帯UNKNOWN）。PLDA/VBxは初版に入れない。チャンク跨ぎdedupは `(start,end,modelId)` で重複投入を防ぐ運用規則を明記。
- 追記(2026-12-10): オフラインAHC `clusterSpeakersAhc` を併存実装し同一フィクスチャ比較で優位を確認した（`docs/validation/e2e-evaluation-2026-12-10.md`）。オンライン方式はストリーミング用途として維持する。
- **overlap**: 分離しない。区間内異質性（半分割embedding間cosine低）等で `isOverlap=true`＋UNKNOWNとし、代表生成から除外する。真の2話者分離は現契約（単一speakerId＋bool）では表現できない限界を明記する。
- **再構築**: 同一話者隣接マージ＋TimeMap復元。短い相づちを消すsmoothingは保守原則に従い行わないかPoCで決める。

ML-03/ML-04 は P1 スコープであり、P0 で話者分離精度を主張しない。

## 4. DER/JER 評価（プロトコル定義。2026-12-10方法論調査で精密化）

- **スコープ確定の順序（pyannote.metrics準拠）**: UEMを明示 → collar と skip_overlap をUEMから掘り抜く（extrude）→ 掘り抜き後にHungarian話者対応付け → DER/JER計算。UEM未指定時は和集合近似になるため、厳密評価ではUEMを必ず宣言する。
- **DER**: (Confusion+FA+Miss) / total。分母totalは掘り抜き後の「参照話者時間の総和」（重複発話は多重に数える）であり壁時計時間ではない。DERは100%を超え得る。集計はファイル合算のマイクロ平均が既定で、マクロ平均（会議単位）は別報告する。
- **JER**: 参照話者ごとに (FA+Miss)/(参照∪対応仮説の和集合時間) を平均（話者等重み）。対応のない参照話者は1.0、対応のない仮説話者はペナルティにならない（常に≤100%）非対称性に注意。過剰な偽話者はJERに現れないためDERと併記必須。
- **collarの定義**: pyannote.metrics の `collar` は総幅（境界中心に ±collar/2）である。文献の「±0.25秒」とは数値が2倍ずれるため、報告にはスコアラ名・版・collar定義（総幅/片側）・値を必ず併記する。主採点は collar=0 とし、collar付きは感度分析として併記する。
- **skip_overlap**: False（採点する）を主条件、Trueを感度として併記。本設計は重複を分離しないためFalseでは他方の話者時間がMissとして現れる（変換方法に依存する点は下記）。
- **UNKNOWNの採点変換（事前登録）**: 主採点は (a) UNKNOWN区間を仮説から落とす（非発話扱い→覆われた参照はMiss）+ UNKNOWN時間率を独立指標として報告。(b) 全て同一ラベル `UNKNOWN` のまま投入は禁止（Hungarianが支配的話者に結び棄権が報われる）。(c) 区間毎固有ID化は感度分析として併記可（独自拡張であり標準ではない）。
- **段別帰属**: DERはFA/Miss/Confusion内訳を常時報告する。加えて oracle VAD 条件（参照発話区間＋自己セグメンテーション）でクラスタリング単体の誤りを見るアブレーションを併記する。
- **VAD単体**: frame単位の Precision/Recall/F1 と Detection Error Rate ((FA+Miss)/参照発話時間、DERとは別物）を、16kHzで512サンプル(32ms)粒度で報告する。Silero公式のROC-AUC（生確率・31.25ms）は閾値非依存の参考であり、後処理後区間の指標とは分ける。短発話の長さ階級別Recallと頭欠落長（onset遅延）の分布を独立に報告する。
- **層別**: 話者数、重複率、SNR、言語、チャネル、チャンク境界跨ぎ。閾値校正はdevのみ、testは固定後に1回。
- **合成信号の位置づけ**: 合成2話者バーストでのE2E実験は「機構の動作・配線・境界精度」の検証であり、実音声DERや閾値較正の証拠にはならない（循環性: 分類特徴と生成特徴が同一の場合成功は構成上保証される）。本リポジトリのE2Eハーネス（oracle経路）の主張はこの範囲に限定する。
- 日本語データの入手可能性は **UNKNOWN**（CALLHOME Japanese はLDC有償契約・電話8kHz、CSJは約90%モノローグ、自前収録は同意設計が必要）。調達可否が確定するまで日本語DER/JER数値を主張しない。

## 証跡

- WeSpeaker: https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md , https://github.com/wenet-e2e/wespeaker/issues/471 , https://mm.kaist.ac.kr/datasets/voxceleb/ , https://cnceleb.org/
- SpeechBrain: https://huggingface.co/speechbrain/spkrec-ecapa-voxceleb , https://github.com/speechbrain/speechbrain/issues/1750
- TitaNet: https://catalog.ngc.nvidia.com/orgs/nvidia/nemo/models/titanet_small , https://developer.arm.com/community/arm-community-blogs/b/ai-blog/posts/on-device-speaker-identification-for-dtvs
- 3D-Speaker: https://modelscope.cn/models/iic/speech_campplus_sv_zh-cn_16k-common
- pyannote/embedding: https://huggingface.co/pyannote/embedding
- DER/JER定義: https://github.com/pyannote/pyannote-metrics/blob/main/src/pyannote/metrics/diarization.py

## 5. 深掘り追補（2026-12-10 第2次調査）

### TitaNet-Small

- ライセンスは **NGC単一チャネル証跡**（NGCカード→NeMoライセンス参照＝Apache-2.0）。公式チャネル間で TitaNet-Large の表示（HF: cc-by-4.0 / NGC: NeMo参照）と EER（0.66% / 0.68%文中）が不一致しており、Smallについても単一証跡である点を条件付PASSの理由として残す。HF LargeのEERをSmallに流用しない。リリース済み Small ckpt の EER は **UNKNOWN**（論文値 1.15% は論文の値。NGCカードの Performance 文は主体と数値が混在する破損文のため引用しない）。
- frontend は export 時に必ず外部化される: export済ONNXの入力は mel `[B,80,T]` + length であり、frontend（25ms窓/10ms hop/hann/512 FFT/per_feature正規化、preemph 0.97、ditherは評価時無効）は Dart/native 側で再現が必要。正本設定は .nemo 埋め込みconfigであり、yamlのコピーだけでは不完全。
- 第三者変換ONNX（sherpa版 40,257,283 B）は直接採用せず、自前export（NeMo公式 `model.export()`）で再現し parity を取る。

### SpeechBrain ECAPA-TDNN

- frontend 参照仕様: Fbank（n_fft400、25ms窓、10ms hop、hamming、center=True）→ log-mel（top_db=80等）→ utterance毎のmel bin別**平均のみ**減算（std_norm=False）。embedding の L2正規化は既定では適用されない（cosine側で正規化）。
- ONNX公式配布なし。古典的 `torch.onnx.export` では STFT が export 不可（Issue #1750 Open 継続）だが、2026年の第三者成功例が2系統ある（dynamo waveform-in一括export、STFTをstrided-convで再構築したFP16版42,324,080 B）。いずれも自前再現＋cosine parity（目安 ≥0.999999 級の主張は第三者報告であり自前で再検証する）が必要。int8量子化で cosine が大きく崩壊した報告例があり、量子化は無検証採用不可。
- 公式EER 0.80%（VoxCeleb1-test Cleaned、HFカード記載）。プロトコルの全仕様はカード範囲のみ確定で、それ以外は UNKNOWN。

### parity検証の順序（両モデル共通）

frontend単体 → backend（同一mel入力でのPyTorch vs ORT embedding cosine）→ end-to-end（波形→自前frontend→ORT）の三層で実施し、batch=1・無padから pad/batch ありへ拡張する。長さ処理（pad位置・pad値、正規化への影響）がずれやすい点を明示的に検証する。モバイル実機RTF/RSSは両モデルとも **NOT_RUN**。

