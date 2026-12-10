# poc/e2e_real — 実音声E2E評価ハーネス（隔離PoC）

LibriSpeech dev-clean の切り継ぎフィクスチャで、話者分離パイプライン
（Silero VAD → Segmentation → TitaNet埋め込み → クラスタリング）を
実行し、DER/JERで採点するための手順。音声・モデルはリポジトリ外に置く。

## 前提（リポジトリ外に用意するもの）

- LibriSpeech dev-clean.tar.gz（OpenSLR SLR12、CC BY 4.0）
- ONNX Runtime 1.24.1 (osx-arm64) の `libonnxruntime.dylib`、`silero_vad.onnx`、
  TitaNet-Small ONNX（自己export版を正本。手順は `poc/ort_silero_poc/tool/export_titanet.py`、
  検証は `docs/investigation/titanet-self-export-2026-12-10.md`。製品採用には別途ゲートが必要）

## フィクスチャ生成

```bash
python3 -m pip install --target /tmp/pylibs -r poc/e2e_real/requirements.txt
PYTHONPATH=/tmp/pylibs python3 poc/e2e_real/prep_librispeech.py \
  --tarball /tmp/librispeech/dev-clean.tar.gz --out /tmp/e2e_real4 --speakers 4
# 雑音条件: --noise-snr-db 10 を追加 / 残響条件: --reverb-rt60 0.4 を追加
```

生成物: `input.f32`（16kHz float32 LE）と `ground_truth.json`。
構成は round-robin ターン＋短発話＋重複区間（SPEAKERS数に依存）。

## ハーネス実行

```bash
cd poc/ort_silero_poc
ORT_DISABLE_TELEMETRY=1 dart bin/e2e_real_harness.dart \
  --lib /tmp/schnee_poc/ort/onnxruntime-osx-arm64-1.24.1/lib/libonnxruntime.dylib \
  --silero /tmp/schnee_poc/model/silero_vad.onnx \
  --titanet /tmp/titanet_export/titanet_self.onnx \
  --input /tmp/e2e_real4/input.f32 --out-dir /tmp/e2e_real4_out
```

出力モード: `direct_titanet`（基準）、`direct_proxy`、`via48_titanet`、
`direct_titanet_hyst`、`direct_titanet_ahc`、`direct_titanet_hyst_ahc`、
`direct_titanet_flat`、`direct_titanet_flat_ahc`（deadband無しの対照）、
`direct_titanet_lenient_ahc`（緩いVAD）、`direct_titanet_ahc_w12k`（短窓）。
`--gt` を渡すとOracle分解モード（`oracle_ahc`、`oracle_seg_ahc`、
`oracle_seg_online`）が有効になる。`--sim-threshold` で類似度閾値を変えられる。
各仮説JSONに elapsedSec / rtf（ホスト計測）を含む。

## 採点と検証

```bash
PYTHONPATH=/tmp/pylibs python3 poc/e2e_real/score_der.py \
  --gt /tmp/e2e_real4/ground_truth.json \
  --hyp /tmp/e2e_real4_out/hyp_direct_titanet_ahc.json --crosscheck

PYTHONPATH=/tmp/pylibs python3 poc/e2e_real/verify_scorer.py
# 採点器自体の正しさを pyannote.metrics と照合する（全ケース一致が条件）
```

採点プロトコル: UEM明示、collarは総幅（pyannote意味論）、Hungarian対応付け、
UNKNOWN=dropを主条件（`--unknown-mode` で感度分析可）。分母は multiplicity
（重複を話者ごとに数える）。話者別トラックでpyannoteに渡すこと
（同一区間の単一トラック衝突を避ける）。

## 実機評価への接続（NOT_RUN の手順書）

実機RTF/RSS/録音品質は未実施。実施時は以下を証跡として記録すること:

1. 端末機種・OS・ビルド種別（debug/profile）と、フィクスチャのSHA-256。
2. 同一フィクスチャをホスト版と実機版で実行し、DER/JER/RTF/RSSを
   同一条件で比較（本READMEのホスト手順がその基準）。
3. 録音PoC（`poc/flutter_recording_poc`）の実機録音と本ハーネスの接続は
   別途配線が必要（現状未接続）。

全フィクスチャ再生成コマンド（seed既定42、tarball SHAは
`fixture-digests.json` の `librispeech_devclean_tarball` を参照）:

| フィクスチャ | コマンド追加分 |
|---|---|
| e2e_real | `--speakers 2` |
| e2e_real4 | `--speakers 4` |
| e2e_real8 | `--speakers 8` |
| e2e_real10 | `--speakers 10` |
| e2e_real15 | `--speakers 15` |
| e2e_real20 | `--speakers 20` |
| e2e_real4_noise | `--speakers 4 --noise-snr-db 10` |
| e2e_real4_reverb | `--speakers 4 --reverb-rt60 0.4` |
| e2e_holdout8 | `--speakers 8 --speaker-offset 4 --exclude-speakers 3752,6313,2277,1462` |

共通: `python3 poc/e2e_real/prep_librispeech.py --tarball /tmp/librispeech/dev-clean.tar.gz --out /tmp/<name> ...`
（`PYTHONPATH=/tmp/pylibs` 前提。requirements.txtの固定版のみで再現可能。）

## 再現性の固定（バージョンとダイジェスト）

- Python環境: `poc/e2e_real/requirements.txt`（numpy/scipy/soundfile/
  pyannote の固定版。NeMo export用venvとは別環境であり混ぜない）。
- 素材ダイジェスト: `poc/e2e_real/fixture-digests.json`
  （フィクスチャ音声・GT、モデル、ORTバイナリ、LibriSpeech tarballの
  SHA-256）。生成は `python3 poc/e2e_real/digest_fixtures.py`、
  照合は `--check`（不一致時に exit 1）。
- フィクスチャ再生成は prep の決定論性（固定seed＋同一tarball）で
  同一ダイジェストになることを holdout8 で確認済み。

## 注意

- スプライス朗読は機構検証であり、実会議DERの証拠ではない。
- 派生フィクスチャを共有する場合は CC BY 4.0 の帰属・変更表示が必要。
  音声本体をコミットしないこと。
