# SchneeAudio セキュリティ検証計画

- 版: v0.2-draft
- 作成日: 2026-12-10
- 担当: Lane 6c（検証・ベンチマーク・セキュリティ試験計画）
- 状態: Draft / PoC承認待ち
- 依存: `docs/technical-proposal-v0.1.md` Section 5, 8 / `docs/investigation/oss-audit-*.md`

---

## 1. 外部通信0件の検証手法（最優先）

NFR-08「SDK起因外部通信0件」を検証する。「コードレビューで通信処理が無いことを確認した」だけでPASSにしない。以下の手法を組み合わせる。

| # | 手法 | 検出能力 | 限界 | 実施フェーズ |
|---|---|---|---|---|
| 1 | **Android ネットワーク権限無しビルド** | `AndroidManifest.xml` から `INTERNET` / `ACCESS_NETWORK_STATE` 権限を削除した状態でビルド・実行。ネットワーク呼び出しがあればクラッシュする | Platform Channel経由でホストアプリ側が通信する場合は検出不可（SDK自身の通信のみ対象） | PoC以降 |
| 2 | **iOS ATS (App Transport Security) 制限** | `Info.plist` で `NSAllowsArbitraryLoads = false` を強制し、例外ドメインを空にする。HTTPS通信もブロックされる | ローカルhostへの通信はATS対象外。また、許可リスト方式のため未知のプロトコル(UDP等)はカバーしきれない | PoC以降 |
| 3 | **実機パケットキャプチャ** | Android: `tcpdump` / mitmproxy。iOS: Remote Virtual Interface (RVI) + Wireshark。SDK初期化〜破棄までの全パケットを記録し、SDKプロセス由来の送信パケットが0であることを確認 | OSレベルのテレメトリ(iOS diagnostics等)とSDK通信の区別が困難な場合がある。ポート番号・宛先IPでフィルタする | PoC以降 |
| 4 | **依存バイナリのシンボル検査** | FFI経由でリンクするNativeライブラリ(SpeexDSP等)のELF/Mach-Oシンボルテーブルを `nm` / `readelf` で走査。`socket`, `connect`, `sendto`, `curl_*`, `http_*` 等のネットワーク関連シンボルの存在を確認 | シンボルが存在しても実際に呼ばれない場合がある(false positive)。動的ロード(dlopen)経由は静的検査で漏れる | OSS採用時 |
| 5 | **Dartソースのgrep検証** | `dart:io` の `HttpClient`, `Socket`, `RawSocket`, `InternetAddress` 等のimport/useを `grep -rE` で検索。pubspec.yamlの依存パッケージがnetwork系を含んでいないことを確認 | 難読化やreflective callは検出不可。ただしSchneeAudioではreflection不使用方針のため有効 | 常時(CI) |
| 6 | **OpenSSF Scorecard / SAST** | 依存OSSのScorecardで `Dangerous-Workflow` やネットワーク関連の警告を確認 | Scorecardはリポジトリレベルの評価であり、ビルド済みバイナリの検査ではない | OSS監査時 |

**判定基準:** 手法1〜5のすべてで通信が検出されない場合に限り PASS。いずれかで検出された場合は原因を特定し、SDK由来であれば FAIL。

---

## 2. モデル供給の完全性検証（ML-01）

**OSS 暫定値扱い:** 本検証計画で参照する OSS 監査結果（oss-audit-dsp-system.md / oss-audit-ai-ml.md）は暫定値であり、一次証跡取得後に確定する。一次確認 NOT_RUN の OSS に関する検証項目は NOT_RUN として扱う。

ローカルVAD/Embeddingモデルに関する障害注入試験。

| 障害シナリオ | 注入方法 | 期待される挙動 | 確認項目 |
|---|---|---|---|
| モデル未配置 | モデルファイルが存在しないパスを指定 | `ModelNotPlacedError`（親: SchneeAudioError、コード: `MODEL_NOT_PLACED`）を返す。VAD/Embeddingをスキップし録音セッションは継続 | エラーコード `MODEL_NOT_PLACED`、`modelFileName`、録音継続 |
| digest不一致 | モデルファイルを1byte改変し、期待digestと不一致にする | `ModelDigestMismatchError`（親: DataIntegrityError、コード: `MODEL_DIGEST_MISMATCH`）を返す。推論を開始せずスキップする | エラーコード `MODEL_DIGEST_MISMATCH`、`expectedDigestPrefix`/`actualDigestPrefix`、推論未実行の証跡 |
| 破損モデル | 不正なONNX形式(ヘッダ破壊、truncated file)を配置 | sherpa-onnxランタイムがエラーを返し、SDKが `PipelineError` でラップ。クラッシュしない | プロセス生存、エラー伝播 |
| OOM | 巨大モデルを配置、または意図的にメモリ圧迫状態で推論開始 | `ResourceExhaustedError`（コード: `RESOURCE_EXHAUSTED`）。ML worker Isolateが隔離され、メイン録音Isolateに影響しない | Isolate分離、録音継続、native handle解放 |

**エラー型の区別（Core契約 v0.2-draft §5.1.1）:**
- モデル未配置 → `ModelNotPlacedError`（`SchneeAudioError` の直接サブクラス）
- digest不一致 → `ModelDigestMismatchError`（`DataIntegrityError` のサブクラス）
- OOM → `ResourceExhaustedError`（`SchneeAudioError` の直接サブクラス）

テスト実装時は、この3つのエラー型を混同しないこと。特に「モデル未配置」を `ResourceExhaustedError` でアサーションすると誤判定となる。

**録音継続の確認手順:**
1. 録音セッションを開始
2. ML推論を並行して起動
3. 上記障害を注入
4. 録音セッションの `AudioFrame` 生成が途切れないことを確認（gap=0）
5. ML側のエラーが `SchneeAudioError` 階層で通知されることを確認

---

## 3. 悪意ある入力ファイル検証（DSP-02）

PCM16 WAV限定の入出力における耐性試験。

| 攻撃ベクトル | テストケース | 期待される挙動 |
|---|---|---|
| WAVヘッダ偽装 | RIFFシグネチャは正常だが、fmt chunkの `wFormatTag` が PCM(1) 以外(例: IEEE_FLOAT=3, ALAW=6) | `FormatMismatchError` で拒否 |
| 長さフィールドオーバーフロー | data chunk サイズが `0xFFFFFFFF` またはファイル実サイズを大幅に超える | `DataIntegrityError` で拒否。バッファ確保を試みない |
| 切り詰め(truncation) | ヘッダは正常だがdata部が宣言サイズの半分しかない | `DataIntegrityError` で拒否 |
| 巨大チャンク宣言 | LIST/INFO等の変換対象外chunkが異常に大きい | 対象外chunkを安全にスキップまたは `ResourceExhaustedError` |
| ゼロバイトファイル | 空ファイルを入力 | `FormatMismatchError` または `DataIntegrityError` |
| 非WAVファイル | PNG, PDF等を.wav拡張子で入力 | `FormatMismatchError` |

**検証方法:** 各ケースのfixtureファイルを手動またはスクリプトで生成し、WAV reader関数に渡す。例外がthrowされること、かつその例外が `SchneeAudioError` のサブタイプであることを確認。catchされない例外でプロセスが死なないことを確認。

---

## 4. ログ秘匿の検証

提案書 Section 8: 「原音・Embedding・文字起こしを既定ログへ含めない」。

| 検証対象 | 検証方法 | 合格条件 |
|---|---|---|
| `AudioFrame.data` | SDK内の全 `print()`, `log()`, `debugPrint()` 呼び出しをgrep。`AudioFrame.toString()` がdata内容を含まないことを確認(現行contracts.dart:125-126はformat情報のみ) | PCM生データがログ出力に含まれない |
| Embedding | ML推論結果の `Float32List` がログに出力されないことを確認。`SpeakerResult.toString()` 等に埋め込まれていないか検証 | 特徴量ベクトルがログ出力に含まれない |
| 文字起こし | SDK自体はASR/TTSを含まない(P0対象外)が、Alignment入力として受け取るテキストセグメントがログされないことを確認 | 入力テキストがログ出力に含まれない |
| エラーメッセージ | `SchneeAudioError.message` にユーザー音声内容が含まれないことを確認 | メッセージは構造化エラーコードとメタデータのみ |

---

## 5. 障害注入と復旧試験

| 障害 | 注入方法 | 期待される復旧挙動 | 関連要件 |
|---|---|---|---|
| 権限拒否 | Android: マイク権限を拒否した状態で録音開始 | `SchneeAudioError` を返し、セッションを開始しない。クラッシュしない | IO-01 |
| OS割り込み | 通話着信、アラーム、Bluetooth切断 | `formatRevision` インクリメント、discontinuity イベント発行。再開はOS制約に従う | IO-01, core-contracts §2.2 |
| ストレージ不足 | ダミーファイルでディスクを満杯にする | 書込み失敗を通知。部分ファイルを保護(atomic rename)。`ResourceExhaustedError` | IO-02, Section 8 |
| プロセス強制終了 | `kill -9` またはOSによるOOM kill | 完了済みチャンクとチェックポイントから回復。強制終了中の録音継続は保証しない | Section 8 |
| デバイス変更 | Bluetooth→内蔵マイクへの自動切替 | `formatRevision` インクリメント、新しい `AudioFormat` 発行 | core-contracts §2.2 |

---

## 6. SBOM / LICENSE 通知の生成・検証手順

### 6.1 SBOM生成

1. 採用決定済みの全OSS依存についてSPDX識別子を記録（DSP監査レポート Section 8参照）。
2. CycloneDX CLI または spdx-sbom-generator でSBOM(JSON/XML)を自動生成。
3. 推移依存(sherpa-onnx → ONNX Runtime等)もSBOMに含める。
4. CIパイプラインで `dart pub deps --json` の出力と突合し、漏れを検出。

### 6.2 LICENSE通知

1. 各OSSの `COPYING` / `LICENSE` ファイルを `assets/licenses/<spdx-id>/` に格納。
2. アプリ内ライセンス表示画面で一覧できることを確認。
3. BSD-3-Clause / Apache-2.0 のNOTICE要件を満たす。

### 6.3 更新時回帰テストのトリガ条件

| トリガ | 実施内容 |
|---|---|
| 依存バージョン更新(pubspec.lock変更) | SBOM再生成、LICENSE差分確認、NFR-08再検証 |
| CVE アラート受信(OSV.dev/NVD) | 影響範囲評価、48時間以内にパッチ適用可否を判断 |
| 新しいOSS依存追加 | ハードゲート全項目の再審査 |

---

## 7. 依存 allowlist の運用案

| 項目 | 方針 |
|---|---|
| 承認権限者 | プロジェクトリード(人間) + oss-auditor(Lane 6)のハードゲート通過が前提 |
| 記録場所 | `docs/investigation/oss-audit-dsp-system.md` および `oss-audit-ai-ml.md` の判定表 |
| 追加フロー | oss-auditorがハードゲート評価 → レビュー → リード承認 → allowlist追記 → SBOM更新 |
| 禁止事項 | allowlist外の依存をpubspec.yamlに追加しない。推移依存も監視対象 |
| 定期見直し | 四半期ごとにallowlist上の全依存についてメンテナンス状況・CVEを再確認 |

---

*本書は設計文書であり、実装コード・CIファイル・テストスクリプトを含まない。*
