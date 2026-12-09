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
- **overlap**: 分離しない。区間内異質性（半分割embedding間cosine低）等で `isOverlap=true`＋UNKNOWNとし、代表生成から除外する。真の2話者分離は現契約（単一speakerId＋bool）では表現できない限界を明記する。
- **再構築**: 同一話者隣接マージ＋TimeMap復元。短い相づちを消すsmoothingは保守原則に従い行わないかPoCで決める。

ML-03/ML-04 は P1 スコープであり、P0 で話者分離精度を主張しない。

## 4. DER/JER 評価

- 指標定義: DER = (FA+Miss+Confusion)/正解発話時間（Hungarian対応付け、collar と skip_overlap を明示）。JER = 話者毎 (FA+Miss)/(和集合) の話者平均。本設計は重複を分離しないため `skip_overlap=false` のDERでmissとして現れる（正しい評価として採用し、`true` 版も併記して限界を分離表示する）。
- UNKNOWN は1話者に潰さず区間毎固有IDとして数え、UNKNOWN率（時間割合）を独立指標で報告する。
- 層別: 話者数、重複率、SNR、言語、チャネル、チャンク境界跨ぎ。閾値校正はdevのみ、testは固定後に1回。
- 日本語データの入手可能性は **UNKNOWN**（CALLHOME Japanese はLDC有償契約・電話8kHz、CSJは約90%モノローグ、自前収録は同意設計が必要）。調達可否が確定するまで日本語DER/JER数値を主張しない。

## 証跡

- WeSpeaker: https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md , https://github.com/wenet-e2e/wespeaker/issues/471 , https://mm.kaist.ac.kr/datasets/voxceleb/ , https://cnceleb.org/
- SpeechBrain: https://huggingface.co/speechbrain/spkrec-ecapa-voxceleb , https://github.com/speechbrain/speechbrain/issues/1750
- TitaNet: https://catalog.ngc.nvidia.com/orgs/nvidia/nemo/models/titanet_small , https://developer.arm.com/community/arm-community-blogs/b/ai-blog/posts/on-device-speaker-identification-for-dtvs
- 3D-Speaker: https://modelscope.cn/models/iic/speech_campplus_sv_zh-cn_16k-common
- pyannote/embedding: https://huggingface.co/pyannote/embedding
- DER/JER定義: https://github.com/pyannote/pyannote-metrics/blob/main/src/pyannote/metrics/diarization.py
