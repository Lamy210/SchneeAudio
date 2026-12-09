# ONNX Runtime + Silero VAD 検証手順（2026-12-10）

- 位置づけ: 第一ML候補（ORTランタイム＋Silero VAD）について、**検証手順を確定**した記録。本書は採用を承認しない。実行系の検証はすべて **NOT_RUN**（ダウンロード・ビルド・実機実行は未実施）。
- ゲート: Lane 4 は「OSSハードゲート＋モデル重みライセンスの双方が一次証跡で合格」まで BLOCKED（`docs/design/lane-gates.md`）。

## 1. テレメトリ遮断

### 確定した事実

- ≥v1.29 の公式ビルド（Android/iOS 含む）は 1DS テレメトリ既定ON。公式モバイル配布物の設定JSONに遮断フラグは含まれない。
- 確実な遮断はビルド時: ≥1.29 は `--no_telemetry`（CMake: `-Donnxruntime_USE_TELEMETRY=OFF`）。≤1.28 は `--use_telemetry` を付けないことが条件（版固定必須）。
- 環境変数 `ORT_DISABLE_TELEMETRY=1` は ≥1.29 の非Windowsでのみ有効（初期化前に設定が必要）。API の `DisableTelemetryEvents` 単独では初期化前送信を保証できない。
- **罠:** CI 環境変数（CI/GITHUB_ACTIONS 等13種）が真値だとテレメトリが自動抑制される。CI 上の「通信ゼロ」PASS は疑似陽性になり得るため、検証時は CI 変数を外す。

### PASS条件（PoCで実測）

1. CMakeCache に `onnxruntime_USE_TELEMETRY=OFF`。2. バイナリに1DSエンドポイント文字列なし。3. CI変数を外した状態でアイドル＋推論を通し DNS/TCP 接続ゼロ・1DSキャッシュ生成ゼロ。環境変数方式のみの採用は、ライブラリロード前の設定を証明しない限り PASS にしない。

## 2. SBOM

- ORT: MIT、`ThirdPartyNotices.txt` と `cmake/external/deps.txt`（依存台帳）が一次証跡。公式SBOM公開はなし（UNKNOWN）。
- Silero: MIT。ONNXファイルだけを同梱する使い方ではモデル自体が1コンポーネント（SHA-256付き）。
- 生成ツール第一候補: `cdxgen`（OWASP CycloneDX、SPDX変換対応）＋ `cyclonedx-cli validate`。生成後 `deps.txt` と突合し差分に説明を付ける。
- PASS条件: SBOMが validate を通過し、ORT版・MIT・Sileroモデル成分（ハッシュ付き）が含まれ、`ThirdPartyNotices.txt` との差分に説明があること。現状 **NOT_RUN**（未取得）。

## 3. CVE照合

- `microsoft/onnxruntime` の公開Security Advisoriesは0件（ただし「脆弱性なし」の証明にはならない）。報告窓口はMSRC。
- 固定版の決定はリリースノートの Security Fixes を重視（例: v1.24.1 に Critical Fixes、v1.30.1 に memory-safety fixes）。
- 照合手順: OSV API を Maven / PyPI / GIT の3系統で照会＋SBOM経由の `osv-scanner`＋リポジトリAdvisory確認。1系統のみでPASSにしない。
- Sileroモデル自体はデータファイルでありCVE概念の対象外（改竄検知はSHA-256で担保）。現状 **NOT_RUN**（固定版未決定）。

## 4. ARM64入手経路

- Android: Maven Central `com.microsoft.onnxruntime:onnxruntime-android`（公式手順で展開し `jni/arm64-v8a/libonnxruntime.so` と headers を取り込む）。サイズは UNKNOWN（未計測）。
- iOS: CocoaPods `onnxruntime-c`（C API版。.zip アーカイブ＋SHA-256チェックサムが公式SwiftPMリポジトリに保持）。スライス `ios-arm64`、deploy target iOS 15.1。
- PASS条件: 座標・URL・SHA-256・MITを一次情報と一致させ、`arm64-v8a` と `ios-arm64` の存在とサイズを記録できること。現状 **NOT_RUN**。

## 5. Silero VAD 互換性（重要）

- 標準ONNX契約: `input` float32 **[1,576]**（16kHz: 補完済み64＋新規512）または [1,288]（8kHz）、`state` [2,batch,128]、`sr` int64。出力 `output` と `stateN`。
- **生512サンプルだけでは確率がほぼ0になる silent failure が公式Issue #771で確認済み。** context（64/32）の補完と state 保持・reset 手順が必須で、参照実装（Python `OnnxWrapper`）との一致テストを PoC の必須条件とする。
- ハッシュ: upstream は SUMS を公開していないため、固定タグの git blob から自計算する（v6.2系の参考値 2,327,524 bytes / sha256 `1a153a22…` は突合用。v6.3は要再計算で UNKNOWN）。
- ライセンス表記の混乱: LICENSE本文はMITだがREADMEバッジのaltテキストは「CC BY-NC 4.0」。オーナーがDiscussion #817でONNXファイルについて「MIT」と回答済み。証跡としてLICENSE本文（固定タグ）とDiscussionを保存し、alt不一致は未解消の表記問題として残す。
- `silero_vad_16k_sequence.onnx` は別契約（オフライン専用）であり標準ローダーと互換なし。混同しない。
- PASS条件（PoC）: Python参照と確率列の一致（許容誤差はPoCで固定、目安1e-4）、区間境界のフレーム一致、reset再現性、context有無の差が検出できること。現状 **NOT_RUN**。

## 6. Dart FFI から ORT C API

- エクスポートは **`OrtGetApiBase()` のみ**。残りは版付き不変の関数ポインタ表 `OrtApi` 経由。`GetApi(version)` は範囲外で nullptr を返すため、版pinとnullの構造化エラー処理が必須。`GetVersionString()` で実版確認。
- PoC は (a) 固定版 `OrtApi` レイアウト生成で最小検証、製品化時に (b) Cシム（数個の素のC関数）への移行を検討。
- 最小シンボル集合: ブートストラップ（OrtGetApiBase/GetApi/GetVersionString）、エラー、環境（CreateEnv/ReleaseEnv）、セッション一式、入出力introspect、テンソル/Run、Release系全般。初版はCPU EP固定、借用型テンソル（Dartバッファ生存管理）で開始。

## 総括

Lane 4 ゲート（一次証跡での合格）は、§1通信実測・§2 SBOM生成・§3 CVE照合・§5ハッシュ自計算とライセンス表記解消・実機ARM64推論一致が揃うまで BLOCKED を維持する。最も重要な判断は (1) 公式配布物か `--no_telemetry` カスタムビルドか（本命はカスタムビルド）、(2) Silero context の silent failure への参照一致テスト必須化、(3) FFI の版pinとnull処理。

## 証跡

- Privacy/ビルド: https://github.com/microsoft/onnxruntime/blob/main/docs/Privacy.md , https://github.com/microsoft/onnxruntime/releases/tag/v1.29.0
- SBOM: https://github.com/microsoft/onnxruntime/blob/main/ThirdPartyNotices.txt , https://github.com/cdxgen/cdxgen
- CVE: https://github.com/microsoft/onnxruntime/security/advisories , https://google.github.io/osv.dev/api
- 配布物: https://onnxruntime.ai/docs/install/ , https://github.com/microsoft/onnxruntime-swift-package-manager/blob/main/Package.swift
- Silero: https://github.com/snakers4/silero-vad/blob/master/src/silero_vad/utils_vad.py , https://github.com/snakers4/silero-vad/issues/771 , https://github.com/snakers4/silero-vad/discussions/817
- C API: https://github.com/microsoft/onnxruntime/blob/main/onnxruntime/core/session/onnxruntime_c_api.cc , https://onnxruntime.ai/docs/api/c/struct_ort_api_base.html
