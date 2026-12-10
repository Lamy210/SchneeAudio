# 実音声E2E評価結果（2026-12-10）

- 対象: `poc/ort_silero_poc/bin/e2e_real_harness.dart`（Silero VAD →
  Segmentation → TitaNet/Proxy埋め込み → クラスタリング）＋
  `poc/e2e_real/score_der.py`
- フィクスチャ: LibriSpeech dev-clean切り継ぎ（音声はリポジトリ外 `/tmp`）。
  話者数2/4/8、短発話（0.5秒）、重複区間（1.5秒）を含む。
  雑音条件は4話者＋白色雑音SNR 10dB（`prep_librispeech.py --noise-snr-db`）。
  これは朗読スプライスであり、実会議DERの証拠ではない。
- 採点: `score_der.py`（multiplicity分母、`--unknown-mode drop`、
  collar 0）。`verify_scorer.py` で全ケースが pyannote.metrics と一致
  （DER・全構成要素・JER、collar 0/0.25、oracle、重複プローブ）。
  日本語会議フィクスチャはライセンス上入手可能な無料データが無く BLOCKED。

## DER / JER（同一フィクスチャ・同一採点条件）

フィクスチャはレビュー指摘（重複区間の混音が半波整流になっていた
`np.maximum` の誤用）を修正して再生成したもので、数値は再生成後の再測定。
埋め込みモデルは第三者変換版でなく自己export版を使用
（`docs/investigation/titanet-self-export-2026-12-10.md`、同一結果を再現）。

| フィクスチャ | 方式 | DER | JER |
|---|---|---|---|
| 2話者 (16.0s) | direct_titanet（単一閾値VAD＋オンラインcentroid） | 0.467 | 0.492 |
| 2話者 | + ヒステリシスVAD（+min_speech/min_silence） | 0.473 | 0.494 |
| 2話者 | + flat対照（deadband無し、同後処理） | 0.466 | 0.492 |
| 2話者 | + AHC | 0.467 | 0.492 |
| 2話者 | direct_proxy（mel平均） | 0.388 | 0.405 |
| 4話者 (26.0s) | direct_titanet | 0.519 | 0.520 |
| 4話者 | + ヒステリシスVAD | 0.519 | 0.520 |
| 4話者 | + flat対照 | 0.519 | 0.520 |
| 4話者 | + AHC | 0.508 | 0.506 |
| 4話者 | + ヒステリシス＋AHC | 0.508 | 0.506 |
| 4話者 | direct_proxy | 0.618 | 0.695 |
| 8話者 (46.0s) | direct_titanet | 0.642 | 0.660 |
| 8話者 | + ヒステリシスVAD | 0.642 | 0.659 |
| 8話者 | + AHC | 0.412 | 0.398 |
| 8話者 | + ヒステリシス＋AHC | 0.411 | 0.396 |
| 8話者 | direct_proxy | 0.779 | 0.847 |
| 4話者＋雑音 | direct_titanet | 0.600 | 0.588 |
| 4話者＋雑音 | + ヒステリシスVAD | 0.600 | 0.584 |
| 4話者＋雑音 | + flat対照 | 0.592 | 0.581 |
| 4話者＋雑音 | + AHC | 0.560 | 0.533 |
| 4話者＋雑音 | + ヒステリシス＋AHC | 0.567 | 0.535 |
| 4話者＋雑音 | direct_proxy | 0.569 | 0.582 |

雑音条件のSNR: 公称10dBは全体RMS基準（無音ギャップ込み）。
発話アクティブ区間のSNRは11.1dB（フィクスチャ生成時に両基準を記録）。

読み取り（過大解釈しない）:

- AHC（average linkage、オフライン）は4/8話者・雑音条件でDERを改善した
  （8話者で 0.642→0.412 と大きい）。オンライン方式では cannot-link と
  曖昧バンドにより UNKNOWN が残りやすく、混在のないスプライスでは
  オフラインの方が不利になりにくい、という機構的な説明が付く。
  実会議（重なり・短発話が多い）での優位は未検証。
  2話者フィクスチャではAHCの改善は無かった。
- ヒステリシスのdeadband単独効果は、flat対照との比較でほぼ中立～微悪
  （雑音条件: flat 0.592 vs hyst 0.600）。min_speech/min_silence後処理の
  バンドル効果も小さい（雑音条件で単一閾値 0.600→flat 0.592）。
  既定ONにはしない判断を維持する。
- 2話者フィクスチャでは mel proxy が TitaNet を上回った（0.388 vs 0.467）。
  極小フィクスチャ（16秒）での逆転であり、話者分離の優劣証拠ではない。
- 雑音条件では全方式ともDERが悪化（4話者: 0.519→0.600級）。
  埋め込み抽出側の耐性が支配的であり、VAD後処理では改善しなかった。

## RTF / RSS（ホストmacOS arm64、Dart JIT、参考値）

- 音声時間に対する処理時間比（RTF、モード別Stopwatch計測。
  via48はリサンプル時間を含む）: 全モード・全フィクスチャの単回計測で
  0.016–0.127（最大はvia48のリサンプル込み値）。ウォームアップ混在の
  参考値であり、方式間の順序付けには使わない。
- プロセス最大RSS: 約489–526MB（`/usr/bin/time -l` の最大常駐を
  測定時記録。採取ログ自体はリポジトリ外のため再検証は未実施）。
  Dart VM＋ORT＋両モデル常駐であり、端末性能の証拠ではなく、
  方式の比較には使わない。
- 実機RTF/RSSは NOT_RUN（実機評価ハーネス手順は `poc/e2e_real/README.md`）。

## 採点器の検証

`verify_scorer.py` の全ケースPASS（2026-12-10実行）:

- フィクスチャ仮説（collar 0 / 0.25）: DER・total・correct・confusion・
  miss・false alarm・JER が pyannote詳細値と一致（許容差1e-9）。
- oracle仮説、非同一重複プローブ、重複見逃しプローブ、時間ずらし
  プローブ（collar 0/0.25）: 全項目一致。
- skip_overlap: 話者別トラックで構築した両者で total が一致。

重要な発見: 同一区間の話者セグメント（A/Bとも9.0–10.5秒）を単一
トラックに載せると、pyannoteは片方の時間軸を落としてDER/JERが
ずれる（当初0.450と報告された差分の原因）。話者別トラック
（`annotation[segment, track] = label`）で構築するのが正しい使い方であり、
採点器側の分母規約差ではなかった。当初文書の説明は訂正済み。

## 未達（NOT_RUN / BLOCKED）

- 2〜20話者の層別評価: 8話者まで組成済み。10/15/20話者層は
  VoxConverse/Earnings-21等の調達が前提（BLOCKED、ライセンス調査は
  `docs/investigation/speaker-embedding-2026-12-10.md` 参照）。
- 日本語会議DER: 無料・明確ライセンスの供給源が無く BLOCKED。
- 実会議（残響・遠距離・実重なり）DER: NOT_RUN。
- 実機RTF/RSS: NOT_RUN。
