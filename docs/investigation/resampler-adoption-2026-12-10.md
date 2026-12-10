# Pure Dartリサンプラー正式採用ゲート評価（2026-12-10）

- 位置づけ: ADR-010（第一候補指定）の根拠。SpeexDSPは製品候補から除外し比較ベンチマーク対象のみとする（人間指示）。
- 実測環境: ホスト macOS arm64、Dart 3.12.2（JITおよびAOT）。実機計測は **NOT_RUN**。

## 1. 周波数応答（ホスト実測スイープ、既定ZC=32）

`packages/schnee_audio_dsp/tool/resampler_sweep.dart` による正弦波注入＋Goertzel計測。

48kHz→16kHz（出力ナイキスト8kHz）:

| 入力周波数 | 振幅 | dB | 区分 |
|---|---|---|---|
| 100Hz〜6kHz | 1.0000 | 0.0 | 通過域 |
| 7kHz (0.875×Nyq) | 1.0002 | 0.0 | 通過域 |
| 7.5kHz (0.9375×Nyq) | 0.9892 | -0.1 | 遷移帯 |
| 9kHz (1.125×Nyq) | 0.00017 | **-75.3** | 阻止域 |
| 12kHz | 約0 | -107 | 阻止域 |
| 19kHz | 約0 | -133 | 阻止域 |

48kHz→44.1kHz / 44.1kHz→48kHz: 通過域の全周波数で振幅≈1.0000。16kHz→48kHz: 7kHzまで1.0002、7.5kHzで0.989（遷移帯）。出力数は全ケースで `floor` 規則と一致。

既定ZCの根拠: ZC=16では9kHz折り返し -39dB、ZC=32で -75dB、ZC=64で -90dB（いずれもホスト実測）。既定はコストと抑圧のバランスで32に決定した。

## 2. SciPy比較（ホスト実測、`poc/resampler_benchmark/compare_scipy.py`）

比較は3層に分離する（方法論調査に基づく）:

- **Tier A 同係数**: Dartと同一プロトタイプ係数を `upfirdn` で再現しLCMスライスで中心化（位相別正規化まで一致させた最終版）。振幅は全ケースで6桁一致（差 ≤1.3e-8）、インパルス峰・位置・峰値も一致、内部区間の最大差はインパルスで9.3e-10。実装の正しさの証明。
- **Tier B 既定対決**: SciPy `resample_poly` 既定（Kaiser β=5、半長10×max比、float64入力）vs Dart既定（Blackman、ZC=32、Float32入出力）。窓・タップ数・演算量（約3.2倍差）が同時に異なるため「同等条件」ではなく「既定設定同士」の比較として扱う。下表はTier B。
- **Tier C 同等品質**: G1/G2ゲートを両者が満たす最小演算量の比較。未実施（UNKNOWN）。

THD+N（440Hz、残差法）: Dart製品 -152dB（48k→16k）/ -119dB（44.1k→48k）、SciPy既定（float64層）-158dB / -71dB、同係数（float64層）-158dB / -119dB。48k→16kの差（6dB）はFloat32量子化層、44.1k→48kでは両者一致し差は係数層に起因しないことを確認した（層分離の帰属をケース別に明記する）。

同一fixtures（float32正弦）に対する SciPy `resample_poly`（float64経路）との比較:

| ケース | Dart振幅 | SciPy振幅 | 備考 |
|---|---|---|---|
| 440Hz 48k→16k | 1.000000 | 1.000734 | 両者とも通過域で正確 |
| 7000Hz 48k→16k | 1.000171 | 0.971185 | SciPyは帯域端が-6dB点の設計のため7kHzで減衰 |
| 9000Hz→alias 7000Hz | 0.000172 (-75dB) | 0.029570 (-31dB) | Dartが抑圧で優位（SciPyの遷移帯が広い） |
| 19000Hz→alias 3000Hz | 0.0000002 (-133dB) | 0.000136 (-77dB) | 両者十分に抑圧 |
| 440Hz 44100→48000 | 0.999998 | 1.000135 | 同等 |
| インパルス位置 | 333 | 333 | 両者とも期待位置と一致（zero-phase） |
| インパルス峰振幅 | 0.2755 | 0.2751 | 一致 |

出力数: 割り切れる長さでは両者 `floor` と一致。SciPyは `ceil(N*up/down)` 規則のため、割り切れない長さでは最大1サンプル差が出る（末尾サンプルの包含差。品質指標とは分離して扱う）。

## 3. WebRTC仕様（ソース確認。実測はNOT_RUN）

- PushSincResampler: Blackman窓32タップ、33通りの量子化カーネルの線形補間、カットオフプリスケーリング0.9×min(fs)/2。遅延式 16/fs_in は「見越し量」でありタイムスタンプずれではない。ブロックは同期間ペア固定・繰り越し規則の設計が前提。抽出コスト（GN/Bazelツリー）が大きい。
- 本調査ではビルド・実測をしていないため、WebRTCの通過域/阻止域の実数値は **UNKNOWN**。比較ベンチマーク対象としての仕様参照に留める。

## 4. ストリーミング・遅延・Flush

- rndチャンク分割（全P0比12方向・44.1kHz含む）でオフラインとビット一致をテストで固定。
- flush後総数 = `floor(totalIn*out/in)` を長さ0..130の全値で検証。
- 遅延: タイムスタンプ位置ずれは0（中心核）。初回出力に必要な入力数は `latencyInputSamples = floor(halfWidth)+1`（48k→16k既定で97サンプル）として公開し、サンプル単位供給で実測一致を確認。
- 左端は切り捨て＋再正規化のため非LTI（端部誤差は内部最大誤差（2.6e-7）に対し約74000倍（最大値基準の再計算値）だが有界）。仕様として文書化済み。

## 5. AOT・ARM64・SIMD・メモリ

- AOT: `dart compile exe tool/resampler_sweep.dart` が成功し、生成バイナリ（Mach-O arm64）がホストで実行できることを確認。JIT/AOT間の数値差は丸め誤差の範囲。
- 実機RTF: **NOT_RUN**。スイープ全体のホスト実行時間（約0.2〜0.7秒、起動時間支配）は性能証跡として使用しない。
- SIMD: 本実装は明示的SIMDなしのスカラーループ。Dart VMの自動ベクトル化は **UNKNOWN**。
- メモリ: ストリーミングhistoryはcompactionにより有界（200kサンプル投入後も保持量は上限以下をテストで確認）。係数キャッシュは位相数に比例（最大441カーネル。16000→44100で out/gcd=44100/100=441。ZC=32で1カーネル65タップ×(オフセット4B+正規化係数Float64 8B)×441 ≈ 344KiB）。

## 6. 正式採用ゲート（ADR-010）への対応

| ゲート | 状態 |
|---|---|
| G1 通過域（≤0.9×Nyqで振幅≥0.98） | PASS（ホスト実測） |
| G2 阻止域（≥1.125×Nyqで≤-50dB） | PASS（ホスト実測、-75dB） |
| G3 出力数規則（floor厳密） | PASS |
| G4 遅延（位置ずれ0、見越し量の公開） | PASS |
| G5 実機性能（RTF≤0.1暫定基準） | **NOT_RUN**（未達の場合はネイティブ再検討が発動） |
| G6 メモリ（有界history） | PASS（ホスト実測） |

## 7. 最適化とベンチマーク（ホスト、2026-12-10追補）

実装最適化（いずれも参照実装との一致をテストで固定）:

- 正規化済みFIR係数（Float64）の位相キャッシュ。内部区間は除算なしの内積のみ。端部のみ部分和で再正規化（分母フロアは利用可能カーネル割合×0.5でスケール。短入力の増幅を有界化しつつ長信号の終端DCを保存）。
- Typed履歴（Float32List＋compaction、チャンクは8192スライスで処理し一時メモリを有界化）。
- Identity Fast Path（同一レートのストリーミングはコピーのみ、遅延1）。
- 有限値入力からのFloat32オーバーフローを防ぐ出力飽和（±3.4028235e38）。
- flush後に履歴とキャッシュを解放。

品質プロファイル（ZC=zero crossings/side）:

| プロファイル | ZC | 48k→16k 9kHz折り返し | 備考 |
|---|---|---|---|
| fast | 8 | -17dB（9kHz折り返し、実測） | コスト最小。通過域7kHzでも-1.3dBと減衰が大きいため、帯域端精度が不要な用途に限定 |
| speech | 16 | -39dB |
| balanced（既定） | 32 | -75dB | 通過域7.5kHz=0.989 |
| highQuality | 64 | -90dB | コスト約2倍（balanced比） |

AOTベンチマーク（`tool/resampler_benchmark.dart`、3秒信号・5回中央値、ホストarm64）:

- 最適化後 最大RTF（全16ペア）: オフライン0.082（44100→48000、246ms/3秒）、ストリーミング0.065。同一5ペアでの最適化前→後（AOTオフライン）: 16000→24000 38→42ms（ノイズ範囲）、16000→44100 117→79ms、16000→48000 149→68ms、24000→16000 121→84ms。JITでは同一レートストリーミング168ms→1ms（Identity Fast Path）。
- 最適化前（同一5ペア比較）: AOTオフライン最大0.050（部分集合のため直接比較は参考）。JITでは同一レートストリーミング168ms→1ms（Identity Fast Path）、16k→44.1kオフライン627ms→142ms。
- 数値の前提: ホストJIT/AOTであり、実機RTF（G5）は **NOT_RUN**。SIMDは使用していない（スカラーループ。自動ベクトル化は UNKNOWN）。

ベンチマーク条件と注意: 数値は当該ホスト（macOS arm64、Dart 3.12.2）での一例であり、再実行で数倍の変動がある（プロセス起動・熱・負荷依存）。RTF≤0.1 の結論はその変動幅でも維持されることを確認済みだが、正確なミリ秒値は証跡として引用しない。RSSはプロセス全体の現在値でありペア別の帰属はできないため、本書では引用しない。同一5ペアでの最適化前後比較のみが有効な対照である。

全12方向メトリクス（測定可能な方向。48000→44100は阻止域測定点なしのためnull）（`tool/resampler_metrics.dart`、ZC=32）: 通過域リップル最大0.001dB、阻止域ワースト-75dB（ダウン時1.125×Nyq点）、アップ時イメージ≤-114dB（帯域内イメージがない方向は該当なし）、THD+N（440Hz）-114〜-152dB、境界最大誤差≤0.037、インパルス遅延誤差0（全方向）、出力数規則一致。

下流ハーネス:

- Mel特徴量（合成音声様信号、48k→16k）: 全プロファイルでネイティブ16kHzに対するフレームcosine中央値≈1.0、中心化cosineも≈1.0、ビン別MAE中央値 ≤0.00024dB（信号が低周波主体のため差が出にくい点に注意）。
- Silero VAD（`poc/ort_silero_poc/bin/vad_harness.dart`）: 全プロファイルで一致率1.0、MAE≤6.1e-5（合成信号、ホスト）。
- 実音声E2E（LibriSpeech dev-clean切り継ぎ2話者＋重複1区間、Silero→Segmentation→TitaNet→クラスタリング→DER採点）: 自前採点器DER 0.519 / JER 0.517。pyannote.metricsとの照合は当初DER 0.450と相違したが、同一区間のA/B重複セグメントを単一トラックに載せた際のpyannote側トラック衝突（Aの時間軸1.5秒脱落）が原因と判明し、話者別トラックで構築し直すとDER・全構成要素・JERが一致した（`poc/e2e_real/verify_scorer.py` で全ケースPASS）。旧「分母規約差」の説明は誤りであり、本行で訂正する。Mel proxy経路はDER 0.601。合成トーンに対するSileroは分布外で検出が弱く（oracle経路でのみ分離成功）、実音声DERの証拠にはならない。サンプル数・話者は極小（2話者・14.5秒）であり、閾値較正には使わない。拡張評価（4/8話者・雑音・AHC比較）は `docs/validation/e2e-evaluation-2026-12-10.md`。
- ASR/Embeddingへの影響: **NOT_RUN**（承認済みモデルなし）。

## 証跡

- スイープ: `dart run tool/resampler_sweep.dart [--zc=16|32|64]`（本リポジトリ `packages/schnee_audio_dsp/tool/`）
- SciPy比較: `poc/resampler_benchmark/compare_scipy.py` + `packages/schnee_audio_dsp/tool/export_resampler_fixtures.dart`（実行環境: Python 3.9 / numpy 1.26.4 / scipy 1.13.1、コマンド `PYTHONPATH=/tmp/pylibs python3 poc/resampler_benchmark/compare_scipy.py /tmp/schnee_cmp`）
- WebRTC仕様: webrtc.googlesource.com `sinc_resampler.h/cc`, `push_sinc_resampler.h/cc`（main `bfe015a…`）
- SciPy仕様: `resample_poly` 公式ドキュメントおよびソース（フィルタ半長10×max(up,down)（約分後）、出力数ceil規則、zero-phase補正）
- SpeexDSP体制: `docs/investigation/speex-upstream-2026-12-10.md`
