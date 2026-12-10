# PoC合格基準（事前定義）とホスト検証結果

- 版: 2026-12-10（本書は各PoCの**事前**合格条件を定義し、実行可能なホスト検証の結果を記録する。実機が必要な項目は NOT_RUN とし、合格を主張しない）
- ゲート位置づけ: PoC着手許可 ≠ 開発GO ≠ 正式採用 ≠ リリースGO（`docs/design/lane-gates.md` の4段階分離）

## 1. リサンプラーPoC（Pure Dart windowed-sinc、隔離実験）

事前基準:

| # | 項目 | 基準 | ホスト結果 |
|---|---|---|---|
| R1 | 出力数 | 全比・奇数長で `floor(N*out/in)` と完全一致 | **PASS**（リテラル値テスト含む） |
| R2 | 通過帯保存 | 440Hz振幅誤差 ≤2%（48k→16k、内部区間） | **PASS**（実測 0.79999 / 目標0.8） |
| R3 | アンチエイリアス | ADR-010 G2: 出力ナイキストの1.125倍以上の折り返し ≤ -50dB | **PASS**（9kHz入力で-75dB、19kHzで-133dB。既定ZC=32） |
| R4 | 周波数仕様 | 7kHzで振幅≥0.95、7.5kHzで≥0.8、9kHz折り返し<0.02、10kHz折り返し<0.005 | **PASS**（テストで固定） |
| R5 | 遅延 | インパルス位置が解析値（round(1000/3)=333）と一致、振幅 約0.275±0.03 | **PASS**（zero-phase設計、端部は仕様として分離） |
| R6 | ストリーミング | ランダムチャンク分割の出力がオフラインとビット一致、flush後総数一致 | **PASS** |
| R7 | 実機RTF・メモリ | NFR-03暫定 RTF≤0.1（実機AOT） | **NOT_RUN**（ホストAOTでは最大RTF 0.082（44100→48000オフライン）を実測したが、実機CPU・熱条件の証跡にはならない） |
| R8 | 品質プロファイル | Fast/Speech/Balanced/HighQuality の各仕様をスイープで測定し、プロファイル選択根拠を記録 | **PASS**（ホスト実測。ZC=8/16/32/64で阻止域 -17/-39/-75/-90dB（9kHz、48k→16k）） |
| R9 | 下流VAD影響 | リサンプル経由とネイティブ16kHzでSilero確率の一致率・MAEを測定（合成信号） | **PASS**（ホスト。全プロファイル一致率1.0、MAE≤6.1e-5。合成信号は低周波主体であり実音声の証跡ではない） |

## 2. 録音PoC（Flutter plugin、ADR-009比較）

事前基準（ADR-009承認条件と同一）:

| # | 項目 | 基準 | 結果 |
|---|---|---|---|
| C1 | 正確性 | 沈黙ドロップ0、欠落は全件理由付きgap、実フォーマット記録 | ホスト: Dart契約モデルで **PASS**（`RecordingSession`テスト）。Native実機: **NOT_RUN** |
| C2 | 余裕 | 持続drainレート ≥ producerレート × 人間固定倍率 | **NOT_RUN**（倍率Mは人間がPoC前に固定する） |
| C3 | 遅延 | p99 drain遅延 < リング時間予算の人間固定分数 | **NOT_RUN** |
| C4 | CリングFFI同一性 | Dart FFIとNative producerが同一リング実体を見る（同一.so/静的リンク） | ホストFFI実測 **PASS**（clang共有ライブラリで書込み→読出しのloss/位置 semantics一致）。実機: **NOT_RUN** |
| C5 | iOSビルド | Swift/Cコンパイルとリンク（simulator） | **PASS**（`flutter build ios --simulator --no-codesign`、2026-12-10ホストで実行） |
| C6 | Androidビルド | APKビルド | **NOT_RUN**（Android SDK未導入） |
| C7 | チャンネルモック | start/stop/drain/イベント写像 | **PASS**（`flutter test` 3件） |
| C8 | Cリング安全性 | ASan/TSan/UBSanストレスでデータ競合・順序違反なし、loss会計正確 | **PASS**（ホストclang、30万フレーム） |
| C9 | Androidビルド | debug APKがビルドでき、ring `.so` が含まれる | **PASS**（SDKなし環境からSDK 36/NDKを整備してビルド。実機録音はNOT_RUN） |

## 3. ML PoC（ORT＋Silero、ホスト）

事前基準:

| # | 項目 | 基準 | 結果 |
|---|---|---|---|
| M1 | バインディング | `GetApi(24)` 非null、`GetVersionString` がpin版と一致 | **PASS**（1.24.1） |
| M2 | 推論往復 | CreateEnv→Session→Run→Release がエラーなく完了、出力dims検証 | **PASS**（[1,1] / [2,1,128]） |
| M3 | 無音判定 | 無音10チャンクの確率がすべて <0.1 | **PASS**（実測 0.0017〜0.0089） |
| M4 | reset再現性 | reset後同一系列がビット一致 | **PASS** |
| M5 | モデル同一性 | SHA-256が独立参照値と一致 | **PASS**（1a153a22…、2,327,524 bytes） |
| M6 | テレメトリ | 無効化ビルドの証跡（CMakeCache OFF、1DS文字列0件、動作確認） | **PASS（ホスト、v1.24.1）**（`docs/investigation/ort-telemetry-build-2026-12-10.md`。≥1.29では `--no_telemetry` ビルドがゲート条件。ネットワーク観測による通信0件の実測とモバイル向けビルドはNOT_RUN） |
| M7 | 実機RTF/RSS・parity | 参照実装との確率列一致（許容誤差はPoCで固定）、実機計測 | **NOT_RUN** |

## 4. 実行コマンド（ホスト再現）

```bash
# Resampler / DSP
cd packages/schnee_audio_dsp && dart test
dart run tool/benchmark.dart   # ホストJIT参考値（証跡にしない）

# Recording契約モデル + Flutter PoC
cd packages/schnee_audio_core && dart test
cd poc/flutter_recording_poc && flutter test && flutter analyze
cd example && flutter build ios --simulator --no-codesign   # PASS実績あり

# ORT + Silero（手順は poc/ort_silero_poc/README.md）
ORT_DISABLE_TELEMETRY=1 dart poc/ort_silero_poc/bin/silero_poc.dart \
  --lib /tmp/schnee_poc/ort/onnxruntime-osx-arm64-1.24.1/lib/libonnxruntime.dylib \
  --model /tmp/schnee_poc/model/silero_vad.onnx
```
