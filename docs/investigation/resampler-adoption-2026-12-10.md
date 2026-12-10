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
- メモリ: ストリーミングhistoryはcompactionにより有界（200kサンプル投入後も保持量は上限以下をテストで確認）。係数キャッシュは位相数に比例（最大441カーネル。16000→44100で out/gcd=44100/100=441。ZC=32で1カーネル65タップ×(オフセット4B+係数4B)×441 ≈ 224KiB）。

## 6. 正式採用ゲート（ADR-010）への対応

| ゲート | 状態 |
|---|---|
| G1 通過域（≤0.9×Nyqで振幅≥0.98） | PASS（ホスト実測） |
| G2 阻止域（≥1.125×Nyqで≤-50dB） | PASS（ホスト実測、-75dB） |
| G3 出力数規則（floor厳密） | PASS |
| G4 遅延（位置ずれ0、見越し量の公開） | PASS |
| G5 実機性能（RTF≤0.1暫定基準） | **NOT_RUN**（未達の場合はネイティブ再検討が発動） |
| G6 メモリ（有界history） | PASS（ホスト実測） |

## 証跡

- スイープ: `dart run tool/resampler_sweep.dart [--zc=16|32|64]`（本リポジトリ `packages/schnee_audio_dsp/tool/`）
- SciPy比較: `poc/resampler_benchmark/compare_scipy.py` + `packages/schnee_audio_dsp/tool/export_resampler_fixtures.dart`（実行環境: Python 3.9 / numpy 1.26.4 / scipy 1.13.1、コマンド `PYTHONPATH=/tmp/pylibs python3 poc/resampler_benchmark/compare_scipy.py /tmp/schnee_cmp`）
- WebRTC仕様: webrtc.googlesource.com `sinc_resampler.h/cc`, `push_sinc_resampler.h/cc`（main `bfe015a…`）
- SciPy仕様: `resample_poly` 公式ドキュメントおよびソース（フィルタ半長10×max(up,down)（約分後）、出力数ceil規則、zero-phase補正）
- SpeexDSP体制: `docs/investigation/speex-upstream-2026-12-10.md`
