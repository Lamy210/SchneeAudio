# SchneeAudio テスト戦略とFixture設計

- 版: v0.2-draft
- 作成日: 2026-12-10
- 担当: Lane 6c（検証・ベンチマーク・セキュリティ試験計画）
- 状態: Draft / PoC承認待ち
- 依存: `docs/technical-proposal-v0.1.md` / `docs/design/core-contracts.md` / `packages/schnee_audio_core/lib/src/contracts.dart`

---

## 1. テスト階層

4層構造でテストを整理する。各層の実行コマンド候補と前提条件を示す。

| 層 | 対象 | 実行環境 | コマンド候補 | 前提条件 |
|---|---|---|---|---|
| L1: Pure Dart単体 | contracts.dartの型・関数・不変条件 | Dart VM / AOT | `dart test` | `packages/schnee_audio_core/pubspec.yaml` 存在。scaffold前は実行不可 |
| L2: 契約テスト | AudioProcessor実装がCore契約を満たすことの検証 | Dart VM | `dart test` | core + 実装パッケージ(dsp/ml)のscaffold完了 |
| L3: 統合テスト | パッケージ跨ぎのパイプライン(BoundedQueue→Processor→TimeMap) | Dart VM | `dart test` または `flutter test` | 全パッケージのscaffold完了、Dart workspace/melos設定 |
| L4: 実機テスト | Android/iOS録音、FFI、Platform Channel、性能測定 | 物理デバイス | `flutter test integration_test/` | 実機確保、Flutter SDK、OS公式APIアクセス |

**注意:** 現在はグリーンフィールドであり、パッケージscaffold前はL1〜L4いずれも実行不可。`dart analyze`, `dart format`, `dart test` は pubspec.yaml と lib/ ディレクトリが存在してから初めて実行可能。

---

## 2. Fixture一覧

### 2.1 合成信号

| 名称 | 仕様 | 用途 | 状態 |
|---|---|---|---|
| 周波数スイープ | 20Hz〜20kHzリニアスイープ、16kHz/48kHz、pcmFloat32、mono/stereo、10秒 | リサンプル精度検証、エイリアシング検出 | 生成スクリプト未作成 [UNKNOWN] |
| インパルス | 単一サンプル=1.0、他=0.0、各種sampleRate | DSPフィルタのインパルス応答測定 | 同上 |
| 既知RMS正弦波 | 440Hz正弦波、振幅0.5(-6dBFS)、理論RMS=0.3536 | RMS/Peak/dBFS計算の精度検証 | 同上 |
| 無音 | 全サンプル=0、各種フォーマット | VAD無音検出、compaction動作確認 | 同上 |
| クリッピング境界 | Int16最大値(32767)/最小値(-32768)近傍の値 | Int16↔Float32飽和変換の検証 | 同上 |
| NaN/Inf含有 | Float32バッファにNaN, +Inf, -Infを混入 | 異常値検証(CORE-01) | 同上 |

### 2.2 日本語会議データ

**重要: 実データは利用・再配布許諾済みのもののみ使用する。**

| 層別条件 | 話者数 | 特記事項 | 状態 |
|---|---|---|---|
| 基本対話 | 2人 | 短い相づち含む | 許諾済みデータ未確保 [UNKNOWN] |
| 小規模会議 | 4人 | 重複発話あり | 同上 |
| 中規模会議 | 8人 | 遠距離話者含む | 同上 |
| 大規模会議 | 10人 | | 同上 |
| 上限付近 | 15人 | | 同上 |
| 上限超過 | 20人 | 外部モデル上限超過シナリオ | 同上 |

- 雑音条件: 静寂環境、オフィス環境(キーボード打鍵、空調)、屋外ノイズ
- 調達計画: 公開コーパス(JSUT, CSJ等)の利用許諾確認、または社内録音データの許諾取得。PoC開始までに最低1条件(2人/静寂)のfixtureを確保する
- 調査結果(2026-12-10): CSJは約90%モノローグ＋有償USB＋再配布禁止条項のため多話者会議DERの供給源にはならない。日本語の無料・明確ライセンス多話者実音声は存在せず(CALLHOME JapaneseはLDC有償)、日本語DER/JERは調達まで BLOCKED とする。供給可能性の層別表は更新しない（未確保の事実を維持する）。

### 2.3 中断・障害Fixture

| 名称 | 仕様 | 用途 | 状態 |
|---|---|---|---|
| 中断音声 | 録音途中でフォーマット変更(sampleRate切替)をシミュレート | formatRevisionインクリメント検証 | 合成可能 |
| gap付き音声 | 意図的にsample positionに不連続を持たせたフレーム列 | discontinuityイベント検証 | 合成可能 |
| 破損WAV | Section 3(DSP-02)のセキュリティ検証計画参照 | 構造化エラー検証 | 生成スクリプト未作成 [UNKNOWN] |

---

## 3. 試験データと閾値調整データの分離

提案書 Section 7 の要求に従い、過学習を防ぐためにデータを分離する。

| データセット | 用途 | アクセス制限 |
|---|---|---|
| 開発用(dev set) | 機能実装中のデバッグ、閾値調整(VAD確度、compaction境界等) | 開発者が自由に使用 |
| 評価用(eval set) | NFR-06のCER/DER最終測定、ベンチマーク結果の報告 | 閾値確定後は変更不可。結果記録時のみ使用 |

**手順:**
1. 全fixtureを開発用と評価用に分割（例: 会議10件のうち7件を開発用、3件を評価用）。
2. 開発用で閾値を調整した後、評価用で一度だけ測定する。
3. 評価用の結果が不合格だった場合、開発用に戻って再調整し、**別の評価用セット**で再測定する。同じ評価用セットでの反復測定は過学習となるため禁止。
4. 分割比率と具体データはPoC時に確定する [UNKNOWN]。

---

## 4. TimeMap の sample 一致検証アルゴリズム案

### 4.1 基本アルゴリズム

合成fixture（元のsample位置が既知の信号）を使用し、以下を検証する。

```
for each entry in TimeMap.entries:
    derived_range = [entry.derivedStart, entry.derivedEnd)
    source_range = [entry.sourceStart, entry.sourceEnd)
    
    // 派生音声の derived_range から実際のsample値を取得
    actual_samples = derived_audio[derived_range]
    
    // 原音の source_range から期待されるsample値を取得
    expected_samples = source_audio[source_range]
    
    // 一致を検証（リサンプルなしの場合、ビット完全一致）
    assert actual_samples == expected_samples
```

### 4.2 Core契約 v0.2-draft 対応の検証手順

Core契約 v0.2-draft（`core-contracts.md` Section 12）で C-01 が解決済み。`TimeMap` に `sourceSampleRate` / `derivedSampleRate` フィールドが追加された。

**リサンプルなしの経路**（`sourceSampleRate == derivedSampleRate`）:
- 基本アルゴリズムをそのまま適用。sample index の直接一致を検証する。

**リサンプルありの経路**（`sourceSampleRate != derivedSampleRate`）:
- 有理数比 `sourceSampleRate / derivedSampleRate` を算出し、`s = floor(d * sourceSampleRate / derivedSampleRate)` で index 変換して対応を検証する。
- `resamplerDelaySamples` は `derivedSampleRate` 基準で補正する。

**注意:** 本検証は v0.2-draft の設計に基づく手順であり、実装完了後に最終検証を行う。現段階では NOT_RUN。

---

## 5. Strict Realtime 違反の検出アプローチ比較

UKN-01 / C-04: strict realtime callbackでの禁止操作（Dartアロケーション、同期I/O、ML推論、ロック取得）の検出手法。

| 手法 | 検出能力 | コスト | 適用フェーズ | 備考 |
|---|---|---|---|---|
| custom_lint (dart custom_lint_builder) | 中: 特定のAPI呼び出し(`File.readSync`, `HttpClient`等)を検出可能。ヒープアロケーション全般の検出は困難 | 低〜中: ルール実装に数人日 | P0以降 | `schnee_audio_core` 向けlintパッケージとして配布可能 |
| analyzer plugin | 高: AST/CFG解析でnew演算子やList.filled等を検出可能 | 高: プラグイン開発に専門知識必要 | P1以降 | 提案書の[UNKNOWN]項目 |
| 実行時アサーション | 中: debugビルドでIsolate.current.debugName等を使い、オーディオスレッド上でのアロケーションを検出 | 低: コード挿入のみ | PoC〜P0 | releaseビルドでは無効化。false negativeあり |
| コードレビュー | 低〜中: 人間の注意力に依存 | 中: レビュー工数 | 全フェーズ | 補助的手段として必須 |
| Native側での検証 | 高: C/C++コールバック内でDart APIを呼んでいないことを静的検証 | 中 | P0 | Platform Channel/FFI境界の検証 |

**推奨:** PoC段階では「コードレビュー + 実行時アサーション(debug build)」で開始し、P0以降でcustom_lintを導入する。analyzer pluginはコストが高いためP1以降に延期。

---

## 6. 契約テスト設計

Core契約(`core-contracts.md`)の各受入条件に対するテスト設計。

| 契約条項 | テストケース | 検証方法 |
|---|---|---|
| §2.1 Int16/Float32飽和・NaN検証 | 境界値(±32767, ±1.0)とNaN/Infを変換 | 出力がクランプされること、NaNがエラーになること |
| §2.2 AudioFormat immutability | const constructorで生成後、フィールド変更不可 | コンパイルエラーで確認(Dart言語仕様) |
| §2.3 AudioFrame区間 | `[startPosition, startPosition + sampleCount)` | endPosition getterの値確認 |
| §2.3 data.length一致 | 不正な長さのTypedDataでAudioFrame構築 | コンストラクタ検証で `FormatMismatchError` を投球(v0.2 §10) |
| §3.1 TimeMapEntry順序 | derivedStart昇順でないentries | ソート検証ロジックで検出 |
| §4.1 borrowed view寿命 | コールバック外でborrowed frameにアクセス | テスト設計でスコープ外参照を検出 |
| §4.2 strict realtime禁止 | リアルタイムパスでアロケーション | Section 5の検出手法 |
| §5.1 エラー階層 | 各エラー型のcode/message/streamId/formatRevision | unit test |
| §5.2 キャンセル | CancellationToken.isCancelled=trueの状態でprocess | CancellationError throw |
| §6.1 AudioProcessor lifecycle | process→flush→reset→disposeの順序 | dispose後にprocessを呼ぶとエラー |
| §3.2 TimeMap.entries不変性 | entriesに外部から追加・削除を試みる | unmodifiable viewが例外を投球(v0.2 §3.2) |
| §7.1 BoundedQueue容量 | capacity=NのキューにN+1個enqueue | DropPolicyに応じた挙動 |

### 実行前提

- `dart analyze`: `analysis_options.yaml` が必要。scaffold前は実行不可。
- `dart format`: `dart format --output=none --set-exit-if-changed .` scaffold後。
- `dart test`: `test/` ディレクトリと `pubspec.yaml` の `dev_dependencies` に `test` パッケージが必要。

---

## 7. 証跡語彙

CLAUDE.mdチームルール第5条に従い、以下の5語のみを使用する。

| 語彙 | 意味 |
|---|---|
| PASS | 検証を実施し、期待結果を満たした |
| FAIL | 検証を実施し、期待結果を満たさなかった |
| BLOCKED | 前提条件(実機未確保等)が満たず検証を開始できなかった |
| NOT_RUN | まだ検証を実行していない |
| UNKNOWN | 情報不足で判定できない。推測で補完しない |

**未実行をPASSと書いてはならない。**

---

## 8. PoC合否ゲートのテスト観点再整理

提案書 Section 10 のPoC決裁ゲートをテスト観点で再整理する。

| ゲート | テスト観点 | 検証方法 | 合否判定 |
|---|---|---|---|
| 1. OSSハードゲート | 依存の安全性 | oss-auditorレポート(Lane 6a/6b) | 全採用依存がハードゲートPASS |
| 2. 実機ビルド | L4テスト基盤 | Android/iOS実機で `flutter run` | ビルド成功 + 基本動作 |
| 3. 録音欠落 | NFR-01 | 実機で録音→AudioFrame数確認 | 欠落0 or 欠落+gap記録 |
| 4. 時刻変換 | NFR-05 | 合成fixtureでTimeMap検証 | sample一致(リサンプル経路は Section 4.2 の v0.2 手順で検証) |
| 5. VAD性能 | NFR-03, NFR-06 | 評価fixtureでRTF/CER測定 | 暫定基準内 |

**未達の場合:** NO-GOまたは縮小スコープの再承認。テスト観点からは「どのゲートがFAIL/BLOCKEDであったか」を正確に記録し、managerに報告する。

---

## 9. 未確定事項まとめ

| ID | 事項 | 状態 |
|---|---|---|
| T-01 | 合成信号生成スクリプトの実装 | [UNKNOWN] scaffold後に作成 |
| T-02 | 日本語会議fixtureの許諾済みデータ確保 | [UNKNOWN] 調達計画進行中 |
| T-03 | 評価用/開発用データの具体的分割比率 | [UNKNOWN] PoCで確定 |
| T-04 | TimeMap検証におけるリサンプル経路のsample rate解決 | **解決済み（v0.2-draft、Section 4.2 参照）**。実装完了後に最終検証 |
| T-05 | strict realtime静的解析ルールの選定 | [UNKNOWN] UKN-01 |
| T-06 | 最低性能端末(4コア/3GB)の具体的機種 | [UNKNOWN] 実機確保後に確定 |
| T-07 | パッケージscaffoldの完了時期 | [UNKNOWN] Lane 1依存 |

---

*本書は設計文書であり、実装コード・テストコード・CIファイルを含まない。*
