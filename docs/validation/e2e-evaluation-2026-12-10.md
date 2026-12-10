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

## DER / JER（同一フィクスチャ・同一採点条件、collar 0）

測定条件の変遷:
- v3まで: 旧frontend（HTK mel、pad-to-16）＋第三者/自己exportモデル
- v6（本節）: NeMo互換frontend（Slaney＋pre-emphasis＋centering＋
  自然対数、exact-length給餌）＋自己export・分類ヘッド除去版モデル。
  frontend parity は cos=1.0 を実証済み
  （`docs/investigation/titanet-frontend-parity-2026-12-10.md`）。
- 雑音条件のSNR 10dBは全体RMS基準（発話アクティブは11.1dB）。
  残響条件は合成RIR（RT60 0.4s、エネルギー正規化）。

| フィクスチャ | direct（オンライン） | +AHC | +hyst+AHC | +lenient+AHC | oracle+AHC | proxy |
|---|---|---|---|---|---|---|
| 2話者 (16s) | 0.467 | 0.546 | 0.552 | 0.544 | 0.407 | 0.388 |
| 4話者 (26s) | 0.453 | 0.509 | 0.509 | 0.503 | 0.349 | 0.618 |
| 8話者 (46s) | 0.382 | 0.412 | 0.411 | 0.405 | 0.201 | 0.779 |
| 10話者 (56s) | 0.385 | 0.409 | 0.411 | 0.400 | 0.165 | 0.820 |
| 15話者 (81s) | 0.392 | 0.409 | 0.402 | 0.379 | 0.145 | 0.904 |
| 20話者 (106s) | 0.413 | 0.405 | 0.403 | 0.382 | 0.135 | 0.904 |
| 4話者+雑音10dB | 0.594 | 0.624 | 0.631 | 0.649 | 0.442 | 0.569 |
| 4話者+残響RT60 0.4s | 0.587 | 0.634 | 0.636 | 0.642 | 0.442 | 0.711 |

（各値はDER。JERは同表の付録ログで記録。oracleはGT VAD使用。）

### Oracle分解による原因帰属

- **VADのmissが支配的**: フルパイプラインのmissは7–32秒なのに対し、
  oracle VADでは構造的な重複部1.5秒のみ。DERの過半はVAD境界の取りこぼし。
- **埋め込み＋クラスタリングの床**: oracle+AHCでも DER 0.09–0.44が残る
  （多くは重複区間のconfusionと雑音・残響時の埋め込み劣化）。
- オンライン方式（centroid、margin付き）は正しいfrontendで
  大きく改善した（8話者 0.642→0.382、20話者 0.701→0.413）。
- lenient VAD（onset .35/offset .20）はmissを減らすがFA/confusionが増え、
  純利益は条件依存（15/20話者で最良、雑音・残響では最悪）。既定にしない。
- 短い窓（0.75s）は全条件で大幅悪化（confusion増）。1.5s窓を維持する。
- 残響RT60 0.4sではoracleでも0.35→0.44へ悪化し、VADにも効く。

### 類似度閾値スイープ（正しいfrontendでの感度）

AHC（average linkage）のDER。旧frontendでの較正（0.5）は使えない。

| フィクスチャ | thr | 0.3 | 0.4 | 0.5 | 0.6 | 0.7 |
|---|---|---|---|---|---|---|
| 4話者 oracle | | 0.093 | 0.093 | 0.349 | 0.535 | 0.628 |
| 4話者 direct AHC | | 0.411 | 0.411 | 0.509 | 0.573 | 0.719 |
| 8話者 oracle | | 0.040 | 0.040 | 0.201 | 0.361 | 0.415 |
| 8話者 direct AHC | | 0.322 | 0.382 | 0.412 | 0.468 | 0.553 |

適正域は 0.3–0.4（本フィクスチャ群）。実会議での較正は NOT_RUN であり、
閾値は製品の固定値にはしない（呼び出し側が較正する契約は既存どおり）。

### モデル最適化（サイズと埋め込みへの影響）

| 版 | サイズ | 埋め込みへの影響 |
|---|---|---|
| 自己export（分類ヘッド込み） | 40,211,183 bytes | 基準 |
| 分類ヘッド除去（logits分岐をグラフから除去） | 27,399,489 bytes（-32%） | embs ビット一致（cos=1.0、maxdiff=0） |
| 動的量子化 INT8/QUInt8（ヘッド除去版から） | 約7.1MB | **FAIL**: embs cosine 0.47/0.45（埋め込み破壊）。採用しない |

## RTF / RSS（ホストmacOS arm64、Dart JIT、参考値）

- 音声時間に対する処理時間比（RTF、モード別Stopwatch計測。
  via48はリサンプル時間を含む）: 全モード・全フィクスチャの単回計測で
  0.016–0.128（最大はvia48のリサンプル込み値）。ウォームアップ混在の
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
