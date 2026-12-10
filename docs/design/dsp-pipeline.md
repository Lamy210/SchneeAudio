# SchneeAudio DSP パイプライン設計書

- 版: v0.2-draft
- 対象: `packages/schnee_audio_dsp`
- 依存: `schnee_audio_core`（Lane 1 確定契約 v0.2-draft に基づく）
- 状態: Pure Dart 部分は実装済み（PCM変換・ゲイン/レベル・WAV・リサンプル数学・ストリーミングPolyphaseリサンプラー）。リサンプラーの第一候補は Pure Dart 実装（ADR-010）。SpeexDSP は製品候補から除外し比較ベンチマーク対象のみ
- 作成日: 2026-12-10 JST
- 担当: dsp-dev (Lane 2)

## 1. リサンプル設計

### 1.1 リサンプラー選定（ADR-010）

**第一候補: Pure Dart Polyphase FIR**（`windowed_sinc_resampler.dart`、ストリーミング＋係数キャッシュ＋flush）。正式採用は ADR-010 のゲート（周波数応答のホスト実測はPASS、実機性能はNOT_RUN）で確定する。

**SpeexDSP は製品依存候補から除外する**（最終リリース1.2.1が2022年、マージ権限47:1集中・リリース権限分散UNKNOWN。`docs/investigation/speex-upstream-2026-12-10.md`）。比較ベンチマークの対象としてのみ扱い、FFI バインディング（旧計画の `resampler/ffi_bindings.dart` 等）は実装しない。libsamplerate / WebRTC / OS API も比較対象に留める（詳細は `resampler-comparison-2026-12-10.md` および `resampler-adoption-2026-12-10.md`）。

Pure Dart 実装の要点:

- Blackman窓sincを直接畳み込みし、位相別係数をキャッシュする（位相周期は最大160、44.1kHz比含む）。
- 中心核（zero-phase）のためタイムスタンプ位置ずれは0。見越し遅れは `latencyInputSamples` として公開する。
- 出力数は `floor` 規則を厳密に守り、flush後の総数と一致する。
- 性能要件（実機RTF）を満たせない場合に限り、成熟ネイティブOSSまたは最小限のネイティブ高速化を再検討する（ADR-003ゲート維持）。
- 品質プロファイル（Fast=ZC8 / Speech=16 / Balanced=32既定 / HighQuality=64）を用意し、用途別に選択できる。いずれも数値精度を犠牲にする高速化は行わず、参照実装との一致をテストで固定する。

**比較評価基準（ベンチマーク対象。いずれも製品候補ではない）:**

| 評価軸 | SpeexDSP | libsamplerate | OS API (Android/iOS) |
|---|---|---|---|
| ライセンス | BSD-3-Clause（COPYING本文で確認。ADOPT候補・暫定） | BSD-2-Clause (POC_ONLY) | OS 標準 |
| メンテナンス | コミット131件/下限6名だがマージ47:1に集中・約8.5ヶ月の空白あり。権限分散は UNKNOWN（speex-upstream調査） | 停滞 (リリース5年停止) | OS 依存 |
| 品質制御 | quality パラメータ 0-10 | converter_type で選択 | 不透明 |
| fixed-point 対応 | あり (`FIXED_POINT` マクロ) | なし (float のみ) | [UNKNOWN] |
| ARM64 SIMD | NEON は meson/autotools 経路のみ（`resample_neon.h`）。**CMake 経路では NEON 無効**。RVV は RISC-V で ARM64 の根拠にならない | 汎用Cのみ | OS 実装依存 |
| ビルド複雑度 | 中 (meson/CMake) | 低 (CMake) | 不要 |
| 遅延 | `get_input/output_latency()` で取得可（品質・比で変動）。API報告値と実測の一致は NOT_RUN | SRC_SINC_* で大 | iOSのみ変換可。遅延取得APIなし（UNKNOWN） |

libsamplerate はメンテナンス停滞のため正式採用せず、PoC での数値比較用に限定する。OS API については、Android にオフライン PCM リサンプル API は存在しない（`AudioTrack.setPlaybackRate` は再生消費速度の変更であり変換ではない）。変換可能なのは iOS `AVAudioConverter` のみで、品質・遅延・出力サンプル数が不透明なため単独採用は不可であり、比較対象に留める（詳細は `docs/investigation/resampler-comparison-2026-12-10.md`）。

### 1.2 有理数比と丸め規則の固定

Core 契約（v0.2-draft）Section 5.1「リサンプル時は有理数比と丸め規則を固定」に従い、P0 でサポートする変換比を以下の有理数に限定する。

| 入力 Hz | 出力 Hz | 比 (in:out) | 既約分数 |
|---|---|---|---|
| 16000 | 24000 | 2:3 | 2/3 |
| 16000 | 48000 | 1:3 | 1/3 |
| 24000 | 16000 | 3:2 | 3/2 |
| 24000 | 48000 | 1:2 | 1/2 |
| 48000 | 16000 | 3:1 | 3/1 |
| 48000 | 24000 | 2:1 | 2/1 |

**丸め規則:**

出力サンプル数の計算は `floor(input_samples * out_rate / in_rate)` とする。端数サンプルの扱いは切り捨て（floor）で統一し、テストでビット一致を検証する。Pure Dart 実装はこの規則を構成上厳密に満たし（flush後総数を含む）、テストで固定する。SpeexDSP 等の比較対象については未検証（NOT_RUN）。

**制約:**

任意のサンプルレート変換（例: 44100 -> 16000）は P0 ではサポートしない。要求された場合は `FormatMismatchError` で拒否する。将来の拡張時には Core 契約の改訂が必要。

### 1.3 Fixed-point vs Floating-point 選択根拠

| 項目 | fixed-point (int16) | floating-point (float32) |
|---|---|---|
| 精度 | 量子化ノイズあり | 高い |
| 性能 (ARM64) | UNKNOWN（NEON経路の実ビルド・実測ともにNOT_RUN） | UNKNOWN（同上） |
| メモリ帯域 | 2 bytes/sample | 4 bytes/sample |
| オーバーフローリスク | ある（飽和処理必要） | 少ない |
| Pure Dart 対応 | fixed-point 演算なし（float32演算のみ） | デフォルト |

**P0 方針:** 内部演算は floating-point (float32) をデフォルトとする。理由:

1. PCM Int16 入力でも、リサンプル前に float32 に変換し、リサンプル後に Int16 に戻すことで、中間演算のオーバーフローを防ぐ。
2. Pure Dart 実装は float32 演算のみで構成し、飽和・NaN検証を変換層と共有する（fixed-point経路を持たない）。
3. モバイル ARM64 における float32 と fixed-point のスループット比較は未実測であり UNKNOWN。CMake 経路では NEON が無効である点も含め、PoC で実測するまでは根拠にしない。

fixed-point モードは PoC で性能差を測定し、メモリ帯域がボトルネックとなる場合に限りオプションとして検討する。その場合も Core 契約の変更は不要（入出力フォーマットは `SampleFormat` で記述されるため）。

### 1.4 Resampler Delay の計測と TimeMap への反映

Pure Dart リサンプラーは中心化カーネル（zero-phase）であり、タイムスタンプ位置ずれは0である。したがって `TimeMap.resamplerDelaySamples` は **0** とする（遅延の織り込み対象なし）。一方で初回出力を得るための見越し量（バッファリング遅延）は `latencyInputSamples` として公開し、ストリーミング配線時に参照する。

**TimeMap への反映方法:**

- `resamplerDelaySamples = 0`（zero-phase中心核のため。SpeexDSP等の因果フィルタの群遅延とは意味が異なる点に注意）。
- 遅延補正は DSP 段で一度だけ適用し、TimeMap エントリ構築時に織り込む。復元はエントリ相対の piecewise 変換で行い、`resamplerDelaySamples` の再適用・再減算は禁止する（二重補正防止。Core 契約 §3.2.1 が正）。

**検証方法:** インパルス信号の出力ピーク位置が解析値（round位置）と一致すること、および初回出力が出力されるまでの入力サンプル数が `latencyInputSamples` と一致することをテストで固定する（実施済み）。

---

## 2. PCM 変換

### 2.1 フォーマット変換の飽和・NaN/Inf 検証

Core 契約 Section 2.1「Int16/Float32 変換時は飽和（clipping）と NaN/Inf 検証を必須とする」に従う。

**Int16 -> Float32:**

```
float_value = int16_value / 32768.0
```

結果は常に [-1.0, 32767/32768.0] の範囲に収まるため、追加の飽和処理は不要。

**Float32 -> Int16:**

1. NaN または Infinity を検出した場合: `FormatMismatchError` を投げる（暗黙のゼロ置換は行わない）。
2. 範囲外値の飽和: `clamp(float_value, -1.0, 1.0)` を適用後、`round(float_value * 32767.0)` で Int16 に変換する。
   - 注意: 正方向の最大値は 32767.0 / 32768.0 ではなく 1.0 * 32767 = 32767 とする。負方向は -1.0 * 32768 = -32768 とする（非対称飽和）。この非対称性は WAV PCM16 の仕様と一致させる。

**Int24 -> Float32 / Float32 -> Int24:**

Int24 は 3 バイトパック（リトルエンディアン）として扱う。符号拡張後に 8388608.0 で除算。Float32 -> Int24 は同様に NaN/Inf 検証と飽和を行う。

**Int16 <-> Int24:**

Float32 を経由せず直接変換する。Int16 -> Int24 は左シフト 8 ビット、Int24 -> Int16 は右シフト 8 ビット（丸めは四捨五入ではなく切り捨て）。

### 2.2 ダウンミックス（ステレオ -> モノ）規則

P0 ではステレオ(2ch) -> モノラル(1ch) のみサポートする。アップミックスは対象外。

**規則:**

```
mono[n] = (left[n] + right[n]) / 2.0
```

- Float32 空間で演算し、必要に応じて Int16 に戻す際に飽和処理を適用する。
- 3ch 以上、または LFE チャンネルを含む入力は `FormatMismatchError` で拒否する。
- Core 契約 Section 2.2 の `channelCount` は 1 または 2 のみを P0 対象とする。

### 2.3 チャネル数・サンプルレート変換の契約遵守

すべての変換操作において、出力 `AudioFrame` の `format` は新しい `AudioFormat` インスタンスとし、`formatRevision` を入力に対してインクリメントする。

- `streamId` は変換前後で同一ストリームなら維持する（異なるストリームの混合は P0 対象外）。
- `sampleRate` / `channelCount` / `sampleFormat` のいずれかが変化した場合、`formatRevision` の更新は必須。
- 変換後の `startPosition` は出力サンプルレート換算で再計算する。元の `startPosition` との変換式は TimeMap に記録する。

---

## 3. WAV PCM16 入出力

### 3.1 最小 Subset 定義

P0 では以下の条件を満たす WAV ファイルのみを読み書きする。

| 項目 | 受入条件 |
|---|---|
| RIFF チャンク ID | `"RIFF"` (0x52494646) |
| WAVE フォーマット | `"WAVE"` (0x57415645) |
| fmt チャンク | `"fmt "` (0x666D7420)、サイズ = 16 |
| AudioFormat | 1 (PCM) |
| BitsPerSample | 16 |
| Channels | 1 または 2 |
| SampleRate | 16000, 24000, 48000 のいずれか |
| data チャンク | `"data"` (0x64617461) |
| エンディアン | リトルエンディアンのみ |

上記以外の形式（IEEE float, A-law, mu-law, 24bit, 32bit, extensible format, 非標準チャンクを含むファイル）はすべて `FormatMismatchError` で拒否する。未知のチャンク（LIST, INFO 等）が存在する場合も拒否する（最小 subset 主義）。

### 3.2 構造化エラーによる拒否

未対応形式・破損入力に対しては、Core 契約 Section 5.1 のエラー階層に従い構造化エラーを返す。

| 障害パターン | エラー型 | 付随情報 |
|---|---|---|
| RIFF/WAVE シグネチャ不一致 | `FormatMismatchError` | `reason: "not_a_wav_file"` |
| PCM 以外 (AudioFormat != 1) | `FormatMismatchError` | `reason: "unsupported_codec", codec_id: N` |
| BitsPerSample != 16 | `FormatMismatchError` | `reason: "unsupported_bit_depth", bits: N` |
| SampleRate が 16k/24k/48k 以外 | `FormatMismatchError` | `reason: "unsupported_sample_rate", rate: N` |
| Channels が 1, 2 以外 | `FormatMismatchError` | `reason: "unsupported_channels", channels: N` |
| ファイルサイズ < 44 bytes | `DataIntegrityError` | `reason: "file_too_small"` |
| data チャンクサイズが奇数 | `DataIntegrityError` | `reason: "odd_data_size"` |
| 宣言サイズと実サイズ不一致 | `DataIntegrityError` | `reason: "size_mismatch"` |
| data サイズ > 2GB (長さオーバーフロー) | `BufferOverflowError` | `reason: "data_too_large"` |
| 未知チャンクの存在 | `FormatMismatchError` | `reason: "unknown_chunk", chunk_id: "..."` |

### 3.3 サイズ検証・破損入力・長さオーバーフローの受入条件

- **最大ファイルサイズ:** 2 GB (2^31 - 1 bytes)。WAV の RIFF チャンクサイズは 32bit 符号なし整数だが、安全のため符号付き 32bit 上限で制限する。これを超える入力は `BufferOverflowError` で拒否する。
- **data チャンクサイズの整合性:** `RIFF chunk size - 36 >= data chunk size` を検証する。不一致は `DataIntegrityError`。
- **読み込み時のバッファ確保:** data チャンクサイズを読んでからバッファを確保する。ヘッダの宣言値だけを信じて巨大バッファを確保しない（OOM 攻撃対策）。
- **書き出し時:** `AudioFrame.data.length` が `sampleCount * channelCount * 2` と一致することを検証してから書き出す。不一致は `PipelineError`。

---

## 4. ゲイン・ピーク・RMS・dBFS

### 4.1 計算定義

すべての計算は Float32 正規化空間 [-1.0, 1.0] で行う。Int16 入力の場合はまず Float32 に変換する。

**ゲイン (Gain):**

```
output[n] = input[n] * gain_linear
```

- `gain_linear` は線形スケール。dB 指定からの換算: `gain_linear = 10^(dB / 20)`。
- ゲイン適用後の値が [-1.0, 1.0] を超える場合は飽和（clamp）する。クリッピングが発生した場合はフラグで通知する（Section 4.3）。

**ピーク (Peak):**

```
peak = max(|sample[n]|) for n in [0, N)
```

- 絶対値の最大値。チャネルごとのピークと全チャネル統合ピークの両方を提供する。

**RMS (Root Mean Square):**

```
rms = sqrt(sum(sample[n]^2) / N) for n in [0, N)
```

- N は解析区間のサンプルフレーム数。本文の実装定義（levels.dart）では overall RMS の分母を全チャンネルサンプル数（frame 数 × channel 数）とする。この定義で固定する。
- RMS 計算における窓関数の適用は P0 では行わない（矩形窓 = 窓なし）。理由は、VAD 候補区間やチャンク分割後の区間全体に対する統計量として使用するため、窓関数によるエネルギー補正が不要だからである。スペクトル解析用の RMS が必要な場合は P1 で検討する。

**dBFS (Decibels relative to Full Scale):**

```
dbfs = 20 * log10(rms)   // RMS dBFS
dbfs_peak = 20 * log10(peak)  // Peak dBFS
```

- rms == 0 または peak == 0 の場合は `-infinity` を返さず、`-200.0` dBFS を下限として返す（実用上の最低値）。
- NaN/Infinity の入力は事前に検証し、`FormatMismatchError` で拒否する。

### 4.2 窓関数の扱い

P0 のゲイン・ピーク・RMS・dBFS 計算では窓関数を使用しない。FFT/STFT（P1）でスペクトル解析を行う際にハニング窓等の適用を検討する。窓関数の種類とパラメータは P1 設計時に確定する。

### 4.3 クリッピング検出

ゲイン適用後または PCM 変換時に、サンプル値が [-1.0, 1.0]（Float32）または [-32768, 32767]（Int16）の範囲を超えた場合、クリッピングとして検出する。

- 検出方法: 飽和前の値と飽和後の値を比較し、差分があればクリッピングフラグを立てる。
- 出力: `ClippingInfo` 構造体（クリッピング発生サンプル数、最大超過量、最初のクリッピング位置）を返す。
- strict realtime callback 内ではアロケーションを伴うクリッピング集計を行わない。カウンタの atomic インクリメントのみ許容する。

---

## 5. FFT / STFT（P1）

### 5.1 P0 では不要であることの明記

提案書 v0.1 Section 4 機能表および CLAUDE.md により、FFT/STFT は P1 スコープである。P0 ではゲイン・ピーク・RMS・dBFS・簡易波形のみを実装し、周波数領域の処理は行わない。

### 5.2 KissFFT 候補の統合方式（P1 設計メモ）

OSS 監査レポートにより KissFFT は POC_ONLY 判定（メンテナー集中度が高い）。P1 で正式採用する場合は以下を確認する:

- mborgerding 以外のマージ権限者の存在確認。
- 代替候補（pffft, FFTW, dart:math ベースの純 Dart FFT）との比較。

**統合アーキテクチャ案（P1 実装時）:**

- KissFFT は単一ヘッダー + 数ソースファイルのため、`schnee_audio_dsp` 内の `third_party/kissfft/` に配置し、FFI で呼び出す。
- 公開 API には `SpectrumResult` 等の Dart 型のみを露出し、`kiss_fft_cpx` 等の KissFFT 型は外部に出さない。
- STFT のホップサイズ、窓関数、FFT サイズは `StftConfig` として Dart 側で定義する。

### 5.3 純 Dart 実装の可能性

P0 の簡易波形表示に必要な程度の DFT であれば、Radix-2 FFT を純 Dart で実装する選択肢もある。ただし性能要件（NFR-03 RTF <= 0.1）を満たすかは [UNKNOWN] であり、PoC で計測する。

---

## 6. アンチエイリアス検証

### 6.1 参照試験の設計

ダウンサンプリング時にナイキスト周波数を超える成分がエイリアシング（折り返し雑音）として現れないことを検証する。

**合成信号フィクスチャ:**

1. **単一周波数スイープ:** 入力サンプルレートのナイキスト周波数付近（例: 48kHz 入力なら 20kHz〜24kHz）の正弦波を生成し、16kHz にダウンサンプリングした後に 8kHz 以上の成分が残っていないことを確認する。
2. **ホワイトノイズ:** 広帯域ノイズを入力し、出力のスペクトルでナイキスト周波数以降にエイリアス成分が現れていないことを確認する（P1 の FFT 実装後に実施可能。P0 では RMS 比較で代替）。
3. **インパルス応答:** 単一インパルスを入力し、リサンプラーの FIR フィルタのリンギング特性が仕様内であることを確認する。

**判定基準:**

- Pure Dart リサンプラー（既定ZC=32）で、出力ナイキストの0.9倍以下が振幅≥0.98、1.125倍以上が-50dB以下に抑圧されていること（ADR-010 G1/G2。ホスト実測PASS、実機はNOT_RUN）。
- libsamplerate `SRC_SINC_FASTEST` との比較で、エイリアス抑圧量が同等以上であること。

### 6.2 テスト実装上の注意

- 期待値は理論計算（sinc フィルタの周波数応答）から導出し、fixture コメントに根拠を記載する。
- 浮動小数点の丸め誤差許容範囲は `1e-6`（Float32 の有効桁数 ~7 桁に準拠）とする。
- 実機での検証結果は別途記録する（P0 時点では [UNKNOWN]）。

---

## 7. スレッド・Isolate モデル

### 7.1 DSP 処理の実行 Isolate

| 処理種別 | 実行場所 | 理由 |
|---|---|---|
| Strict realtime callback（録音） | Native スレッド（OS オーディオスレッド） | Core 契約 Section 4.2 |
| リングバッファ dequeue | メイン Isolate または Worker Isolate | Dart 側の消費 |
| リサンプル (Pure Dart) | Worker Isolate | CPU 集約的、UI ブロック防止 |
| PCM 変換・ダウンミックス | Worker Isolate | CPU 集約的 |
| ゲイン・ピーク・RMS | メイン Isolate または Worker Isolate | 軽量ならメイン可 |
| WAV 読み書き | Worker Isolate | 同期 I/O を含む |

**設計原則:**

- DSP チェーン全体を単一の Worker Isolate で実行するのが基本構成。Isolate 間のデータ転送コストを最小化する。
- `schnee_audio_flutter`（Lane 3）から受け取ったリングバッファのデータを Worker Isolate に `TransferableTypedData` で転送し、DSP 処理後に結果をメイン Isolate に返す。

### 7.2 Strict Realtime Callback との境界

Core 契約 Section 4.2 に従い、Native オーディオスレッド上では以下の操作のみを許可する:

1. Native メモリへの PCM 書き込み。
2. 有界リングバッファへの enqueue（atomic ポインタ更新）。
3. オーバーランカウンタのインクリメント。

**禁止事項（再掲）:**

- Dart ヒープアロケーション
- 同期 I/O
- ML 推論
- GC 誘発操作
- ロック取得

DSP 処理（リサンプル、PCM 変換、ゲイン等）はすべてリングバッファから dequeue した後の Worker Isolate で実行する。コールバック内で DSP を直接呼び出さない。

### 7.3 Isolate 間通信

Core 契約 UKN-03 に関連する。Worker Isolate への `AudioFrame` 転送には `TransferableTypedData` を使用する方針を推奨するが、性能比較（vs SendPort + zero-copy）は PoC で実施する。

---

## 8. バッファ所有権とデータフロー

### 8.1 DSP チェーン内での AudioFrame 受け渡し

DSP チェーンは `AudioProcessor` の直列チェーン（Core 契約 Section 6.2）として構成する。

**所有権モデル:**

| フェーズ | 所有権 | 説明 |
|---|---|---|
| リングバッファ dequeue 直後 | borrowed | Native バッファのビュー。Isolate 間転送不可 |
| Worker Isolate 転送時 | owned (copy #1) | `TransferableTypedData` でコピー |
| PCM 変換後 | owned (copy #2) | 新しい TypedData に書き込み |
| リサンプル後 | owned (copy #3) | 出力サンプル数が変わるため新規確保 |
| ゲイン適用 | in-place (owned) | 既存バッファを上書き。コピーなし |
| 結果キュー enqueue | owned | 下流プロセッサまたはアプリへ |

### 8.2 コピー回数計測

Core 契約 Section 4.1「コピー発生回数を計測メトリクスとして記録する」に従う。

**計測方法:**

- `AudioFrame` に `copyCount` メタデータを持たせる、または DSP チェーンのコンテキストオブジェクトでカウントする。
- 理想的な DSP チェーン（PCM 変換 -> リサンプル -> ゲイン）でのコピー回数は 3 回（Isolate 転送 + PCM 変換 + リサンプル）を上限目標とする。
- ゲイン適用は in-place で行うためコピーを増加させない。

### 8.3 Borrowed View の制約

- borrowed view はコールバックスコープ内でのみ有効。コールバックを抜けると無効になる。
- borrowed view を保持して後で使うことは禁止。必要な場合は即座に owned copy を作成する。
- 二重解放防止のため、borrowed view の dispose は no-op とする。

---

## 9. 提案書 v0.1 との差分・矛盾・要件漏れ

### 9.1 差分

| 項目 | 提案書 v0.1 | 本設計書 | 差分の理由 |
|---|---|---|---|
| リサンプル候補 | SpeexDSP/libsamplerate/OS API 比較 | Pure Dart 第一候補（ADR-010）、SpeexDSP は比較対象のみに除外 | OSS一次調査とホスト実測を反映 |
| FFT/STFT | P0 必須ではない、KissFFT 等 PoC | P1 スコープ、P0 では実装しない | 提案書の意図を明確化 |
| 窓関数 | 言及なし | P0 では不使用、P1 で検討 | RMS 計算に窓関数が不要なため |

### 9.2 矛盾

- 提案書 v0.1 Section 5 要件 DSP-01 に「アンチエイリアスの参照試験」とあるが、具体的な試験方法が未定義だった。本設計書 Section 6 で合成信号フィクスチャによる試験方法を定義した。矛盾ではなく具体化。

### 9.3 要件漏れ

- **Int24 の扱い:** 提案書 v0.1 では Int24 への明示的な言及が少ないが、Core 契約 Section 2.1 で `pcmInt24` が定義されている。本設計書 Section 2.1 で Int24 変換規則を追記した。
- **WAV の最大ファイルサイズ:** 提案書 v0.1 DSP-02 に「サイズ検証」とあるが上限値が未定義。本設計書 Section 3.3 で 2GB 上限を定義した。
- **クリッピング検出の通知方法:** 提案書にクリッピング検出の要件はあるが出力形式が未定義。本設計書 Section 4.3 で `ClippingInfo` 構造体を提案した。

### 9.4 過剰設計の指摘

- 提案書 v0.1 Section 6「精度・処理負荷・利用コストの最適化」に記載の Opus/FLAC 圧縮は DSP パッケージではなく CODEC-01（P1）の対象であり、`schnee_audio_dsp` の設計範囲に含めるべきではない。本設計書では除外している。
- WebRTC APM（AEC/AGC/NS）は ENH-01（P1）の対象であり、P0 DSP 設計では扱わない。

---

## 10. 未決事項

| ID | 項目 | 状態 | 備考 |
|---|---|---|---|
| DSP-UKN-01 | Pure Dart リサンプラーの実機RTF・メモリ（ADR-010 G5） | [UNKNOWN] | 実機PoCで確認（NOT_RUN） |
| DSP-UKN-02 | リサンプル quality パラメータの最適値 | [UNKNOWN] | 音質と性能のトレードオフを PoC で計測 |
| DSP-UKN-03 | fixed-point モードの精度と性能 | [UNKNOWN] | tmatth の recent fix 後に再評価 |
| DSP-UKN-04 | Isolate 間通信の TransferableTypedData vs SendPort 性能 | [UNKNOWN] | Core UKN-03 と連動 |
| DSP-UKN-05 | 実機での DSP チェーン RTF | [UNKNOWN] | NFR-03 暫定基準 <=0.1 の達成可否 |
| DSP-UKN-06 | KissFFT の mborgerding 以外のマージ権限者 | [UNKNOWN] | P1 採用判断に影響 |
| DSP-UKN-07 | 3ch 以上のマルチチャンネル処理 | [UNKNOWN] | P0 では 1ch/2ch のみ。将来要件次第 |
| DSP-UKN-08 | アンチエイリアス抑圧量の目標値 (-60dB 等) | [UNKNOWN] | PoC で校正 |
| DSP-UKN-09 | WAV 書き出し時のメタデータチャンク要否 | [UNKNOWN] | P0 最小 subset では除外方針 |
| DSP-UKN-10 | strict realtime path の静的解析ルール | [UNKNOWN] | Core UKN-01 に依存 |

---

## 付録 A: 数値テストの Fixture と期待値の根拠（方針）

実装時に各テストで以下の情報を必ず記載する:

1. **入力 fixture の生成方法:** 数学的定義（例: `sin(2 * pi * 440 * t)`）またはバイナリファイルの出所。
2. **期待値の算出根拠:** 理論式、参照実装（scipy/numpy 等）、または手計算の過程。
3. **許容誤差:** Float32 演算では `1e-6`、Int16 演算では `+/-1 LSB` を基本とする。リサンプルではフィルタ特性に応じた更大的な許容範囲を設定する（PoC で確定）。
4. **実機性能:** 実機で測定していない場合は「未測定」と明記し、PASS 判定の根拠に含めない。

---

*本設計書は 2026-12-10 時点の Core 契約 v0.2-draft および OSS 監査レポートに基づく。実装開始前に Core 契約の確定版と照合すること。commit / push / branch 変更は行わない。*