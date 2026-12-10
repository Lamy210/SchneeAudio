# ONNX Runtime テレメトリ無効ビルド検証（2026-12-10）

- 対象: ONNX Runtime v1.24.1 を macOS arm64 でソースビルドし、
  テレメトリ無効を実証すること
- 結論: **PASS**（同等措置による。リテラルな `--no_telemetry` フラグは
  v1.24.1 に存在しないため使えない）
- 成果物: リポジトリ外 `/tmp/ort_build/`（バイナリはコミットしない）

## バージョン条件の整理（重要）

| 対象 | テレメトリ既定 | 無効化手段 |
|---|---|---|
| ≤1.28 の公式POSIXバイナリ | POSIX向け1DS自体が無い（文字列スキャンでも0件） | そもそも組み込まれていない |
| ≥1.29 の公式バイナリ／build driver | **ON**（`--use_telemetry` opt-in から opt-out `--no_telemetry` へ変更、PR #29872） | build driver の `--no_telemetry` |
| CMake直接ビルド（全版） | OFF（`option(... OFF)`） | `-Donnxruntime_USE_TELEMETRY=OFF` の明示指定で固定 |

v1.24.1 の build driver には `--no_telemetry` が無く（実測:
`error: unrecognized arguments: --no_telemetry`）、`--use_telemetry` は
Windows専用opt-in引数として定義され macOS では追加されない。
そのため本検証では同等措置として
`--cmake_extra_defines onnxruntime_USE_TELEMETRY=OFF` を明示した。

製品ゲートの含意:
- ≥1.29 を採用する場合は `--no_telemetry` ビルドが必須
  （build driver経由では CMake 定義より driver 側が優先される構造のため）。
- ≤1.28 カスタムビルドでも、既定OFFに依存せず明示OFFを固定する。
- 環境変数 `ORT_DISABLE_TELEMETRY=1` は ≥1.29 の防御策として併用できるが、
  初期化前にアプリ側が設定済みである前提があり、SDK単体では保証できない
  （v1.24.1ソース内に同変数の参照は無く、この版では該当なし）。

## ビルド条件と結果

| 項目 | 値 |
|---|---|
| 環境 | macOS 26.5.2 / arm64（Apple M4、10コア、RAM 24GiB）、cmake 4.3.4、clang 21、ninja 1.13.2 |
| Python | Homebrew 3.12.16 の venv（システム3.9.6は要件≥3.10未満のため不使用） |
| タグ | v1.24.1（`470ae160…`）、shallow clone、submoduleは onnx と libprotobuf-mutator のみ |
| コマンド要点 | `--config Release --build_shared_lib --parallel 8 --skip_tests --cmake_extra_defines onnxruntime_USE_TELEMETRY=OFF` |
| 所要時間 | フルビルド 2,281秒（38.0分）。総試行 約45.6分 |

失敗と解消（証跡として記録）:
- 試行1（247秒、38%で停止）: 同梱 protoc 21.12 の生成コードに対し、
  nix の protobuf 35.1 を `find_package` が拾いヘッダ版不一致。
  nix を PATH から外すことで解消（試行2で `Build complete` 100%）。

## 証跡

| 確認 | 結果 |
|---|---|
| CMakeCache | `onnxruntime_USE_TELEMETRY:BOOL=OFF`、`onnxruntime_BUILD_SHARED_LIB:BOOL=ON` |
| 成果物 | `libonnxruntime.1.24.1.dylib` 23MB、arm64、SHA-256 `627c1584…0a82043` |
| stringsスキャン | `mobile.events.data.microsoft.com` 0件（`microsoft.com`/`1ds` 等の指定範囲も0件）。唯一のヒットはシンボル名 `onnxruntime::Telemetry`（no-opスタブ） |
| 依存ライブラリ | Foundation/CoreFoundation/libiconv/libc++/libSystem のみ（otool確認） |
| 動作確認 | CDLLロード成功、GetVersionString=1.24.1。PoCハーネス（Silero/TitaNet自己export版）でも同値PASS |

## 未検証（NOT_RUN）

- ≥1.29 での `--no_telemetry` リテラルビルド（本検証は1.24.1）
- Android/iOS向けビルド（NDK/Xcode toolchain）と実機での動作
- ネットワーク観測による送信0件の実測（文字列スキャンとno-opスタブ確認に留まる）

## 製品ゲートへの反映

- 採用ORTバージョンを固定し、上表の行に応じて無効化手段をSBOMに記録する。
- カスタムビルドのバイナリ自体はリポジトリに含めず、ビルド手順と
  CMakeCache値・SHA-256を証跡として残す。
- `poc-acceptance-criteria.md` の M6（テレメトリ）を本書の結果で更新する。
