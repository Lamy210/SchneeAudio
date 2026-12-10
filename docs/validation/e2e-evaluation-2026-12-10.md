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

| フィクスチャ | 方式 | DER | JER |
|---|---|---|---|
| 2話者 (14.5s) | direct_titanet（単一閾値VAD＋オンラインcentroid） | 0.519 | 0.517 |
| 2話者 | direct_proxy（mel平均） | 0.601 | 0.707 |
| 4話者 (26.0s) | direct_titanet | 0.520 | 0.520 |
| 4話者 | + ヒステリシスVAD | 0.521 | 0.520 |
| 4話者 | + AHC（average linkage） | 0.509 | 0.506 |
| 4話者 | + ヒステリシス＋AHC | 0.510 | 0.506 |
| 4話者 | direct_proxy | 0.627 | 0.702 |
| 8話者 (46.0s) | direct_titanet | 0.612 | 0.638 |
| 8話者 | + ヒステリシスVAD | 0.613 | 0.637 |
| 8話者 | + AHC | 0.421 | 0.432 |
| 8話者 | + ヒステリシス＋AHC | 0.421 | 0.429 |
| 8話者 | direct_proxy | 0.780 | 0.859 |
| 4話者＋雑音10dB | direct_titanet | 0.596 | 0.576 |
| 4話者＋雑音10dB | + ヒステリシスVAD | 0.602 | 0.577 |
| 4話者＋雑音10dB | + AHC | 0.564 | 0.537 |
| 4話者＋雑音10dB | + ヒステリシス＋AHC | 0.570 | 0.538 |
| 4話者＋雑音10dB | direct_proxy | 0.660 | 0.633 |

読み取り（過大解釈しない）:

- AHC（average linkage、オフライン）は全フィクスチャでDERを改善した
  （8話者で 0.612→0.421 と大きい）。オンライン方式では cannot-link と
  曖昧バンドにより UNKNOWN が残りやすく、混在のないスプライスでは
  オフラインの方が不利になりにくい、という機構的な説明が付く。
  実会議（重なり・短発話が多い）での優位は未検証。
- ヒステリシスVAD単独の効果はこのフィクスチャ群では中立～微悪
  （Silero確率が概ね二値化するため）。既定ONにはしない。
- 雑音10dBでは全方式ともDERが悪化（0.520→0.596）。埋め込み抽出側の
  耐性が支配的であり、VAD後処理では改善しなかった。

## RTF / RSS（ホストmacOS arm64、Dart JIT、参考値）

- 音声時間に対する処理時間比（RTF、モード別Stopwatch計測）:
  概ね 0.01–0.06（初回モードのウォームアップを含むためモード間で変動）。
- プロセス最大RSS: 約515MB（Dart VM＋ORT＋両モデル常駐）。
  端末性能の証拠ではなく、埋め込みの有無の比較には使わない。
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
