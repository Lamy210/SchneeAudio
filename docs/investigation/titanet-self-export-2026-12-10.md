# TitaNet-Small 自己ONNX export・Parity検証（2026-12-10）

- 対象: NGC公式 `titanet-s.nemo`（v1.19.0）からの自己ONNX exportと、
  NeMo→ONNX Runtime の数値parity
- 結論: **PASS**（ホストCPU）。exact-length入力では cosine ≒ 1.0。
  ただし export 時に masked convolution がOFFになるため、paddingを
  含むバッチでは元のNeMo（mask ON）との間に差が残る（下記）。
- 成果物: リポジトリ外 `/tmp/titanet_export/`（モデル・venvはコミットしない）。
  再現スクリプト: `poc/ort_silero_poc/tool/export_titanet.py`

## 入手と環境

| 項目 | 値 |
|---|---|
| 公式URL | `https://api.ngc.nvidia.com/v2/models/nvidia/nemo/titanet_small/versions/1.19.0/files/titanet-s.nemo` |
| サイズ | 37,505,605 bytes |
| SHA-256 | `c9d82e1bffb53b240f2ca33c1eff23867869bebadb3ab0f834cc11be83a73ffe` |
| Python | 3.12.16 (Homebrew, macOS arm64) |
| 主要版 | torch 2.15.0 / nemo-toolkit 3.0.0（`[asr]` extras必須）/ onnxruntime 1.32.0 および 1.24.1 の両方で確認 |

注: 素の `nemo_toolkit` では hydra/lightning/librosa が入らず import が
失敗する（`ModuleNotFoundError: hydra`）。`nemo_toolkit[asr]` の導入で解消。

## モデル設定（.nemo内 `model_config.yaml` から取得）

preprocessor（ONNXグラフ外）:
- sample_rate 16000、n_fft 512、window 25ms（win_length 400）、
  stride 10ms（hop_length 160）、hann、features 80、frame_splicing 1、
  normalize per_feature、dither 1e-05

encoder: ConvASREncoder（conv_mask=true）
decoder: SpeakerDecoder（num_classes=16681、pool_mode=attention、emb_sizes=192）

## export結果

- 手順: `EncDecSpeakerLabelModel.restore_from(...)` →
  `model.export(path, input_example=(mel[1,80,300], length[300]), check_trace=True)`
- 結果: 40,211,183 bytes（SHA-256 `cd650507…a6d16`）、IR version 8 / opset 17、
  onnx.checker PASS。NeMo内部検証「verified with onnxruntime: SUCCESS」。
- 入力: `audio_signal` float `[B,80,T]`（実体は生波形ではなく mel）、
  `length` int64 `[B]`
- 出力: `logits` `[B,16681]`、`embs` `[B,192]`
- 警告: export時に masked convolution 25個がOFFにされる。

再現性: リポジトリ内スクリプトでの再exportでも同一SHA-256が得られた
（バイト単位で一致）。

## Parity（同一mel入力、NeMo vs ONNX Runtime）

| ケース | 入力 | embs cosine | max abs diff |
|---|---|---|---|
| 1 | `[1,80,300]`, len=[300] | 0.99999994 | 7.75e-07 |
| 2 | `[1,80,150]`, len=[150] | 1.00000012 | 7.45e-07 |
| 3 | `[2,80,200]`, len=[200,180] | 両方 0.99999994 | 7.75e-07 |

ただしケース3の2番目（paddingあり）を export前のNeMo（mask ON）と比べると
embs cosine=0.99770、max abs diff=0.01970。原因は export による
masked convolution のOFFであり、length==T のケース1/2では export前後で差はない。

運用上の帰結: 本SDKから呼ぶ際は各発話を正確なlengthに切り詰めること
（条件は T==length であり、B=1 はバッチ次元に過ぎず、T>length の
B=1 入力でもpadding差は残る）。padding入力を mask ON の参照実装と
同等とは主張しない。なお現行ハーネスのfrontendはTを16の倍数にpadし
lengthを実フレーム数で入れるため、この形の差を含みうる（全話者同一
frontendのため比較の根拠は壊れないが、参照実装との絶対値比較では留保が必要）。

## PoCハーネスでの確認

自己export版ONNXで `titanet_poc.dart` と `e2e_real_harness.dart` を実行し、
第三者変換版と同一の数値を再現した（合成cosine 0.962/0.028、
4話者フィクスチャ DER 0.519 / AHC 0.508）。今後のPoCでは自己export版を正本とする（第三者変換版のファイルは
正本として扱わない。ハーネスの既定パスも自己export版に変更した）。

## 未検証（NOT_RUN）

- end-to-end parity（同一wav → NeMo preprocessor＋モデル vs
  SchneeAudio frontend mel＋ONNX）。frontend仕様は上表のとおり確定したが、
  Dart frontend が per_feature 正規化等まで一致するかは未検証。
- CoreML Execution Provider での実行。
- 実機（Android/iOS）での実行・性能。

## ライセンス証跡（判断はしない）

NGCカード本文: "License to use this model is covered by the license of the
NeMo Toolkit. By downloading the public and release version of the model,
you accept the terms and conditions of this license."（リンク先は Apache-2.0）。
ダウンロード時に認証・同意画面は表示されなかった（302→署名付きURL）。
ただしHF上のLarge版が CC-BY-4.0 表記である等、表記の混在があり、
重み自体の再配布可否の最終判断は本書では行わない（oss-auditorゲート事項）。
export済みONNX・.nemo のいずれもリポジトリには含めない。
