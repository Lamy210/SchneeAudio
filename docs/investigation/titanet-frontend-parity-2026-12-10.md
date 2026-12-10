# TitaNet Frontend Parity検証と修正（2026-12-10）

- 対象: Dart frontend（DSP log-mel）とNeMo preprocessorの一致、および
  ONNXへのpadding給餌の影響
- 結論: **PASS**（修正後）。修正前は embedding cosine 0.53–0.58 でFAILだった。
- 測定素材: LibriSpeech切り継ぎフィクスチャの3区間（長発話2秒、0.5秒短発話、
  重複1.5秒）。基準はNeMo `get_embedding`。
  作業成果物は `/tmp/frontend_parity/`（リポジトリ外）。

## 修正前の不一致（実測）

| 区間 | mel cosine（最適shift+1） | embedding cosine（Dart exact） | embedding cosine（Dart padded現行） |
|---|---|---|---|
| 長発話 | 0.932 | 0.538 | 0.534 |
| 短発話 | 0.235 | 0.124 | 0.124 |
| 重複 | 0.919 | 0.579 | 0.573 |

要因分析（単一要因アブレーション、embedding cosineへの寄与）:

1. **mel尺度 HTK vs Slaney が支配的**（cos −0.45相当）。
   librosa `mel(..., htk=False, norm='slaney')` がNeMoの正解。
2. pre-emphasis 0.97 の欠如（−0.02）。
3. centering の欠如（torch.stft式offset分、−0.01）。
4. 対数（10log10＋80dBクランプ vs ln(power+2^-24)、−0.005〜−0.02）。
5. 標準化の偏りditherは実測で無影響。dither 1e-5 はeval時無効を確認。

padding問題の大きさ: NeMoネイティブでは0（maskが効く）。
自己export ONNX（masked conv OFF）経由では cos −0.005〜−0.024
（短発話では −0.024）。現行方式（pad-to-16）の損失は exact 給餌比で
−0.004〜−0.007 に過ぎず、不一致の主因ではなかったが、exact-length
給餌で無料で除去できる（下記で実施）。

## 修正内容

`schnee_audio_dsp` の `LogMelConfig` に加算的オプションを追加
（既定値は従来動作を維持し、既存テストは全てPASS）:

- `MelScale.slaney` / `MelFilterNorm.slaney`（面積正規化 2/(right−left)）
- `preemphasis`（y[0]=x[0], y[i]=x[i]−c·x[i−1]）
- `frameOffsetSamples`（torch.stft centering相当: pad 256＋窓offset 56）
- `naturalLog`＋`logEpsilon`（ln(power+eps)、クランプなし）
- factory `LogMelConfig.nemoTitaNet()`

PoC frontend（`poc/ort_silero_poc/lib/titanet_frontend.dart`）:
- nemoTitaNet設定で計算し floor(N/160) フレームに切り詰め
- 標準化を不偏版（÷(T−1)、eps 1e-5）に変更
- **pad-to-16を廃止し exact-length mel を返す**

## 修正後のparity（実測、自己export ONNX使用）

| 区間 | mel cosine | mel max abs diff | embedding cosine vs NeMo | emb max abs diff |
|---|---|---|---|---|
| 長発話 | 1.000000 | 3.1e-05 | 1.000000 | 6.6e-07 |
| 短発話 | 1.000000 | 2.1e-05 | 1.000000 | 1.9e-06 |
| 重複 | 1.000000 | 1.6e-05 | 1.000000 | 4.8e-07 |

注: 短発話区間は実質無音（最大絶対値0.0029）だったため、この区間の
数値は一般発話性能を代表しない。長発話と重複区間で判断する。

## DERへの影響（同一フィクスチャ、同一条件）

正しいfrontendでは埋め込み分布が変わり、類似度閾値0.5の較正がずれる
（詳細は `docs/validation/e2e-evaluation-2026-12-10.md` の閾値スイープ）。
オンライン方式は大きく改善した一方（8話者 0.642→0.382）、
AHCは閾値0.3–0.4で最適域が移動した。旧frontendでの較正値は使えない。

## 残課題

- 実機でのfrontend実行時間は NOT_RUN（ホスト計測のみ）。
- 量子化版モデルでのparityは未実施（動的量子化はFAILのため凍結）。
