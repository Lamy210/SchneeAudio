# ML 代替候補 一次調査（2026-12-10）

- 対象: sherpa-onnx の代替候補 ONNX Runtime / LiteRT / Silero VAD / WeSpeaker / 3D-Speaker
- 方法: GitHub API（merged_by・release 作者集計、CODEOWNERS、SECURITY.md）、公式 LICENSE/README、pub.dev API、HF/ModelScope API。取得日はいずれも 2026-12-10。
- 位置づけ: **本書はいずれの候補も承認しない。** 正式採用には本書§残作業の完了と人間の承認が必要。sherpa-onnx の G6 FAIL は維持する。

## 総合（暫定）

| 候補 | 用途 | OSSゲート暫定 | モデル | 備考 |
|---|---|---|---|---|
| ONNX Runtime | 推論ランタイム | 条件付PASS候補（G6: merged_by 下限24名、MIT、非Archive） | N/A | **公式ビルドはテレメトリ既定ON**（Privacy.md確認）。ADR-001対応（`--no_telemetry` ビルド等＋通信0件テスト）が採用条件 |
| LiteRT | 推論ランタイム | 条件付PASS候補（Apache-2.0、CODEOWNERSにcore maintainers 10名、release作者≥4名）。merged_by は bot のみで人間証明不可 | N/A（ONNX→tflite変換が前提、NOT_RUN） | ORT に劣後する代替。変換PoC未実施 |
| Silero VAD | VAD | PASS寄り（MIT、merged_by 下限2名で確定、SECURITY.md存在、CODEOWNERS不在を確認） | 重みもMIT（上流ONNXを直接使う） | G2(CVE) UNKNOWN と SBOM生成 NOT_RUN が残作業 |
| WeSpeaker | Embedding | UNKNOWN | **矛盾あり**: HFカードは Apache-2.0、公式docsは「モデルは対応データセットのライセンスに従う」。モデル毎に法務確認が必要 | merged_by 下限3名でG6はPASS。releaseは1名・2023年最終 |
| 3D-Speaker | Embedding（モデル源） | **FAIL**（継続性: 直近12ヶ月 commit/merged/release とも0、`.github` 自体なし） | ModelScope表示は Apache-2.0（学習データ由来の制限継承は UNKNOWN） | Diarization パイプラインは pyannote.audio 必須（REJECT済み依存を継承）ため不可 |

代替アーキテクチャは「ORT直接FFI（ランタイム）＋ Silero ONNX（VAD）＋ WeSpeaker系ONNX（Embedding）＋ 自前 frontend/clustering」で成立し得る。ランタイム単体では VAD/Embedding/Diarization のアルゴリズムは提供されない。

## 候補別要点

- **ONNX Runtime**: merged_by distinct human 24名、直近15 release で4名。公式 Dart/Flutter はなし（pub.dev のコミュニティ版ラッパーは不採用）。C API からの自前 FFI ラッパーが前提。モバイル `.so`/framework サイズは UNKNOWN（実測要）。
- **LiteRT**: merged_by は copybara bot のみ（人間証明不可）。CODEOWNERS 10名と release 作者≥4名で下限2名はあるが一致未照合。Silero/WeSpeaker の ONNX→tflite 変換可否・精度一致は NOT_RUN。
- **Silero VAD**: merged_by は正確に2名（直近12ヶ月 n=25）。バス係数リスクは残存。モデルは約2.2MB（16k版約1.25MB）。ORT で直接使う構成では sherpa 経由変換物の継承問題は生じない。
- **WeSpeaker**: merged_by 下限3名（G6 PASS）。release 権限実績は1名・2023-07-23最終。ARM64 モバイルビルド手順はリポジトリになし（UNKNOWN）。Diarization レシピは Python/UMAP/HDBSCAN のため、採用時は Embedding のみとし clustering は自前実装。
- **3D-Speaker**: push は 2025-12-08 で停止。モデル表示ライセンスは Apache-2.0 だが学習データ由来制限は UNKNOWN。オンデバイス Diarization は pyannote 依存のため不可。

## 正式採用に残る作業

1. CVE 全域照合（G2 の UNKNOWN 解消）と SBOM 生成実測（G4 の NOT_RUN 解消）。
2. ORT テレメトリ遮断の実証（通信0件テスト）。
3. ARM64 実機ビルドと RTF/RSS/バイナリ増分の実測（現状すべて NOT_RUN）。
4. LiteRT 変換PoC（採用する場合のみ）。
5. WeSpeaker モデルライセンスの法務確定（カード表示と docs の矛盾解消、対象データセット条項確認）。
6. 自前 frontend/clustering の実装・検証と、pyannote を使わない構成の明記。

## 証跡

- ONNX Runtime: https://github.com/microsoft/onnxruntime , https://github.com/microsoft/onnxruntime/blob/main/docs/Privacy.md
- LiteRT: https://github.com/google-ai-edge/LiteRT , https://github.com/google-ai-edge/LiteRT/blob/main/.github/CODEOWNERS
- Silero VAD: https://github.com/snakers4/silero-vad , https://github.com/snakers4/silero-vad/blob/master/SECURITY.md
- WeSpeaker: https://github.com/wenet-e2e/wespeaker , https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md
- 3D-Speaker: https://github.com/modelscope/3D-Speaker （旧 `alibaba-damo-academy/3D-Speaker` はリダイレクト）
