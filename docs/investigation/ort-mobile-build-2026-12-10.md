# ONNX Runtime モバイルビルド検証（2026-12-10）

- 対象: Android arm64-v8a 向けテレメトリOFFビルドと Reduced Operator Build
- 結論: Androidフルビルドは **PASS**（クロスコンパイル＋静的検証）。
  実機/エミュレータでのロード実行は **NOT_RUN**（端末なし）。
- 成果物: リポジトリ外 `/tmp/ort_android/`（フル）、`/tmp/ort_reduced/`（Reduced）。

## Android arm64-v8a ビルド（PASS）

| 項目 | 値 |
|---|---|
| タグ / ABI / API | v1.24.1 / arm64-v8a / android-27（既定） |
| NDK | r28c（`/tmp/android-sdk/ndk/28.2.13676358`） |
| テレメトリ | `onnxruntime_USE_TELEMETRY:BOOL=OFF`（CMakeCacheで確認。既定OFFだが明示指定） |
| 生成物 | `libonnxruntime.so` 18,988,024 bytes、stripped、SHA-256 `889f64ab…937b` |
| ELF | ELF64 LE / DYN / AArch64、SONAME `libonnxruntime.so` |
| DT_NEEDED | libdl / liblog / libm / libc の4件のみ（静的STL、libc++_shared不要） |
| 1DS文字列 | `mobile.events.data.microsoft.com` 0件（`1ds` も0件） |
| 所要時間 | 21.4分（8並列） |

偏差の明記: `onnxruntime_BUILD_UNIT_TESTS=OFF` を追加（`--skip_tests` は
実行省略のみでコンパイルは行われるため、ホストで実行できない
arm64テストバイナリを省いた。共有ライブラリ自体への影響なし）。

## Reduced Operator Build（調査完了／実ビルド結果は下記更新）

一次情報（v1.24.1）で実在を確認:
- フラグ `--include_ops_by_config <file>` と
  `--enable_reduced_operator_type_support`（build_args.py）。
  設定形式 `<domain>;<opset>;<op,...>`。
- 生成ツール `tools/python/create_reduced_build_config.py`（ONNX/ORT両対応）。
  自己export・ヘッド除去版TitaNetから生成した34演算子:
  Add, BatchNormalization, Cast, Clip, Concat, Constant, ConstantOfShape,
  Conv, Div, Equal, Expand, Gather, Less, MatMul, Mul, Not, Pow, Range,
  ReduceSum, Relu, Reshape, Shape, Sigmoid, Slice, Softmax, Sqrt, Squeeze,
  Sub, Tanh, Tile, Transpose, Unsqueeze, Where
- 注意: 設定に無い演算子は実行時にロードできない（カーネル未登録）。
  モデルを差し替えるたびに再生成が必要。optimizerが後付けする演算子は
  Reducedビルドでは自動付加されるが素のminimal buildでは付加されない。

ビルド結果（PASS、クロスコンパイル＋静的検証）:

| 項目 | 値 |
|---|---|
| 設定 | 上記34演算子config（opset 17、`create_reduced_build_config.py` 生成） |
| CMakeCache | `onnxruntime_REDUCED_OPS_BUILD:BOOL=ON`、`USE_TELEMETRY:BOOL=OFF` |
| 生成物 | `libonnxruntime.so` **11,081,264 bytes**（フルビルド比58.4%、19.0MB→11.1MB）、SHA-256 `2328b57d…ee329` |
| 1DS文字列 | 0件、DT_NEEDED はフルビルドと同4件 |
| 実行時互換 | **NOT_RUN**（端末/エミュレータなし。config外演算子を含むモデルはロードできない仕様のため、モデル差し替え時の再生成が必須） |

## 量子化・その他のモバイル向けオプション（調査のみ、実施NOT_RUN）

- 静的/動的量子化にビルド時フラグは無い（モデル変換の問題）。
  動的量子化は本モデルでFAIL済み（emb cosine 0.47）。
- `--minimal_build [extended]`: ORT形式のみ対応。量子化演算子をconfigに
  含める必要がある。`--disable_exceptions` 必須。
- グラフ最適化レベルは実行時設定（GraphOptimizationLevel）であり
  ビルド時フラグではない。
- NNAPI/XNNPACK等のEPは未有効（既定OFF）。効果は実機でしか測れない。

## Silero＋TitaNet統合ReducedとiOS（追記、2026-12-10）

両モデルの演算子を統合したconfig（opset 16の25演算子＋opset 17の33演算子、
和集合39演算子、生成は `create_reduced_build_config.py`、手編集なし）で再検証した。

| 生成物 | サイズ | 静的検証 |
|---|---|---|
| Android統合版 `libonnxruntime.so` | 11,249,824 bytes（フル比 -40.7%、TitaNet単体Reduced比 +168,560 bytes） | AArch64、DT_NEEDED 4件、1DS文字列0件、REDUCED_OPS_BUILD=ON、USE_TELEMETRY=OFF、SHA-256 `7ab889a1…1203d` |
| iOS XCFramework（ios-arm64静的） | バイナリ35,203,016 bytes（静的アーカイブ） | arm64のみ、minos 15.1、1DS文字列0件、REDUCED_OPS_BUILD=ON、USE_TELEMETRY=OFF |

- Android API 27でビルドされ、VERNEEDは LIBC/LIBC_N のみ
  （API≥27のarm64端末でロード可能見込み。API<27は対象外）。
- iOSはシミュレータ/macabiスライス省略・CPU EPのみの構成
  （公式デフォルトからの差異として明記。CoreML/XNNPACKは未有効）。
- 通信遮断の実行時検証は端末なしのためNOT_RUN
  （文字列スキャンとCMake値の確認のみ。「文字列0件」と「実行時通信なし」は区別する）。

## 未検証（NOT_RUN）

- 実機/エミュレータでのロード・推論・メモリ使用量（Android/iOSとも）
- iOSシミュレータ向けスライスとCoreML/XNNPACK EPの構成・性能
