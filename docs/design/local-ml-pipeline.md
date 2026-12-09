# SchneeAudio ローカル ML パイプライン設計書（Lane 4）

> 追補（2026-12-10）: `ModelNotPlacedError` / `ModelDigestMismatchError` は Core 契約・実装に採用済み（本書中の「仮称・追加提案」表現は履歴として残置し、実装内容が正）。
>
> 追補（2026-12-10その2）: 話者分離は pyannote segmentation を使わず、VAD→自前サブセグメント分割→Embedding→既存 `integrateSpeakers`→overlapはUNKNOWN保持 の構成とする（`docs/investigation/speaker-embedding-2026-12-10.md` §3）。重複発話の真の分離は現契約では表現できない限界を明記する。

- 版: v0.2-draft（設計のみ。`schnee_audio_ml` は planned・未作成）
- 対象: `packages/schnee_audio_ml`
- 依存: `schnee_audio_core`（データ契約）、`schnee_audio_dsp`（リサンプル等）
- 状態: PoC 限定設計。正式採用承認済みの AI/ML 依存は現時点でゼロ。
- 作成日: 2026-12-10 JST

---

## 0. 前提と制約の再確認

### 0.1 本設計の位置づけ

本書は Lane 4 の設計ドキュメントであり、実装コードを含まない。提案書 v0.1 が明記する通り、「P0最優先」は PoC の優先度を示す語であり、**採用承認ではない**。OSS 監査レポート（oss-audit-ai-ml.md）のハードゲート判定に従い、現時点では sherpa-onnx / Silero VAD いずれも POC_ONLY である。

### 0.2 参照文書

| 文書 | 役割 |
|---|---|
| `docs/technical-proposal-v0.1.md` | プロジェクト全体の要件・スコープ・暫定基準 |
| `docs/design/core-contracts.md` | PCM/AudioFrame/TimeMap/CancellationToken 等の Core 契約 |
| `docs/investigation/oss-audit-ai-ml.md` | OSS ハードゲート判定、メンテナー調査、モデルライセンス調査結果 |
| `CLAUDE.md` | 開発ルール、エージェント制約、安全規則 |

### 0.3 絶対制約（違反不可）

- 外部通信・モデル自動ダウンロード・クラウドフォールバックを実装しない。
- モデル重みとコードのライセンスを別々に確認する。未承認モデルを同梱しない。
- 異なるモデルの Embedding を直接比較しない。
- セッションを跨ぐ恒久話者 ID は初期対象外。
- 短時間・雑音・同時発話は未確定（UNKNOWN）を許容する。無理に確定しない。
- 推論失敗時も録音を継続する。失敗を握りつぶさない。
- strict realtime callback で Dart アロケーション・同期 I/O・推論を行わない。
- 公開 API に第三者 OSS の型を露出させない。

---

## 1. VAD 統合

### 1.1 採用候補と現状

- **候補:** Silero VAD（sherpa-onnx 経由の評価を含む）
- **OSS 監査判定:** Silero VAD コード=MIT PASS、モデル重み=MIT PASS、リリース作成者下限2名 PASS。ただし sherpa-onnx 経由で使う場合、sherpa 側の G6（実働権限者 >=2）が UNKNOWN のため全体として POC_ONLY。
- **Silero VAD 単体での直接利用:** sherpa-onnx の公式 Dart バインディングが存在するため、PoC では sherpa 経由を優先する。独自 FFI ラッパーは最小限に留める（提案書 Section 4 方針）。

### 1.2 モデル供給方式

- **アプリからのパス指定:** モデルファイル（ONNX 形式等）はホストアプリケーションがアセットまたはローカルファイルとして配置し、SDK にはファイルパスを渡す。
- **自動ダウンロード禁止:** SDK 内部からネットワークを取得してモデルをダウンロードする機能は一切実装しない。
- **モデル未配置時の挙動:** 指定パスにファイルが存在しない場合、構造化エラー `ModelNotPlacedError`（仮称、Core 契約の `SchneeAudioError` 階層に追加提案）を返し、VAD 処理をスキップする。録音パイプライン自体は継続する（ML-01 要件）。

### 1.3 入力形式

| 項目 | 要件 |
|---|---|
| サンプルレート | 16,000 Hz（Silero VAD の要求仕様）。原音が異なる場合は `schnee_audio_dsp` のリサンプラーで変換してから投入する。 |
| チャネル数 | モノラル（1ch）。ステレオ入力はダウンミックス後に投入する。 |
| サンプルフォーマット | Float32（-1.0 ~ 1.0 正規化）を想定。Int16 入力は Float32 への変換が必要。Core 契約の飽和/NaN 検証を適用する。 |
| チャンクサイズ | Silero VAD は固定長ウィンドウ（例: 512 sample = 32ms @16kHz）を要求する。端数はゼロパディングまたはバッファリングで調整する。 |

### 1.4 出力形式

- **確度スコア:** フレーム/チャンク単位の音声区間確率（0.0 ~ 1.0）。
- **区間検出:** 確度が閾値を超えた連続区間を `[start, end)` の半開区間（sample frame index、64bit）で表現する。Core 契約の TimeMap 構造と整合させる。
- **低確度区間の扱い:** 短い相づち、低確度の区間は保守的に保持する（OPT-01 要件）。閾値は PoC で校正する暫定値とし、既定値を断定しない。

### 1.5 CancellationToken 連携

- VAD 処理は Core 契約の `CancellationToken` を受け取る。
- トークンがキャンセル済みの場合、次のチャンク処理に進まず `CancellationError` を返す。
- キャンセル時に sherpa-onnx のネイティブリソース（セッション、テンソル等）を確実に解放する（dispose パターン）。
- 現在実行中の推論呼び出しは強制中断せず、完了を待ってからリソース解放を行う（協調的キャンセル）。

---

## 2. Embedding 抽出

### 2.1 採用候補と現状

- **候補:** sherpa-onnx 経由の話者 Embedding モデル（WeSpeaker 等は評価用、SDK バンドル不可）
- **OSS 監査判定:** WeSpeaker は Apache-2.0（コード）だが ARM64 対応 UNKNOWN、実働権限者 UNKNOWN → POC_ONLY（評価用）。個別 ckpt のライセンス未確認。
- **現時点で正式採用可能な Embedding モデルは存在しない。** 以下は PoC 用の設計スケッチであり、モデル確定後にパラメータを具体化する。

### 2.2 入力要件

| 項目 | 要件 |
|---|---|
| サンプルレート | モデル依存。16kHz を暫定想定とするが、モデル確定後に明記する。 |
| 区間長 | VAD で検出された発話区間を入力する。極端に短い区間（例: 数百 ms 未満）は Embedding の信頼性が低下するため、UNKNOWN 扱いを許容する（ML-02 要件）。 |
| チャネル数 | モノラル。 |
| 前処理 | リサンプル・ダウンミックスは `schnee_audio_dsp` に委譲する。 |

### 2.3 出力形式

- **ベクトル次元:** モデル依存（例: 192, 256, 512 次元等）。モデルごとに次元が異なるため、メタデータとして必ず記録する。
- **正規化:** L2 正規化の有無をモデル版とともに明記する。異なる正規化方式のベクトルを直接比較してはならない。
- **メタデータ:** Embedding 結果には以下の情報を付与する。
  - モデル識別子（モデル名 + バージョン）
  - 入力サンプルレート
  - 正規化方式
  - 元区間の `[start, end)`（原音 sample frame index）
  - 信頼度（不明なら null）
- **異モデル比較の禁止:** 異なるモデルから得られた Embedding ベクトルを直接比較してはならない（CLAUDE.md 必須ルール）。

### 2.4 モデルバージョン管理

- モデルファイルには digest（SHA-256 hex 等）を付与し、ロード時に検証する（Section 3 参照）。
- モデル更新時は Embedding 空間が非互換になる可能性があるため、旧モデルで生成した Embedding と新モデルの Embedding を混在させない。
- セッション内で使用するモデル版は開始時に固定し、途中変更は `FormatMismatchError` 相当のエラーで拒否する。

---

## 3. モデル管理

### 3.1 オフライン供給原則

- モデルはホストアプリがバンドルまたはユーザー領域に配置する。SDK はパスを受け取って読み込むのみ。
- ネットワークからの取得・更新機能は SDK に含めない。

### 3.2 Digest 検証

- モデルロード時、アプリから期待される digest 値（SHA-256 hex 文字列等）を受け取り、実際のファイルハッシュと比較する。
- 一致しない場合は `ModelDigestMismatchError`（仮称）を投げ、推論を開始しない。
- digest の算出アルゴリズムは Core 契約の `inputDigest` と同一方式を用いる。

### 3.3 明示エラー分類

| エラー種別 | 条件 | 挙動 |
|---|---|---|
| モデル未配置 | 指定パスにファイルが存在しない | `ModelNotPlacedError` を返し VAD/Embedding をスキップ。録音継続。 |
| ハッシュ不一致 | ファイル存在だが digest が期待値と異なる | `ModelDigestMismatchError` を返しスキップ。録音継続。 |
| OOM | モデルロードまたは推論中にメモリ不足 | `ResourceExhaustedError`（Core 契約既存）を返しスキップ。ネイティブリソース解放を試行。録音継続。 |
| 推論例外 | ONNX Runtime / sherpa 内部での実行時エラー | `PipelineError`（Core 契約既存）でラップして通知。握りつぶさない。録音継続。 |

### 3.4 モデル更新時の互換性

- モデルファイルの差し替えは、digest 変更によって検出される。
- 旧モデルで処理済みの区間と新モデルでの処理結果を混在させないことをアプリ側に要求する（SDK は session-scoped でモデル版を固定する）。
- 下位互換性の保証は行わない。モデル提供者（アプリ開発者）の責任とする。

---

## 4. エラー処理詳細

### 4.1 ML-01 要件への対応

> 外部通信なしでVADを実行。モデル未配置、ハッシュ不一致、OOMを明示し録音を継続。

- 全 ML 処理はオフライン完結を前提とする。ネットワークアクセス API を一切呼び出さない。
- Section 3.3 のエラー分類表に従い、各障害モードを構造化エラーで通知する。
- エラー発生時、ML パイプラインは当該機能を無効化（バイパス）し、原音データをそのまま下流へ通過させる。録音 Isolate への影響をゼロにする。
- エラーイベントはアプリ側で購読可能なストリームまたはコールバックで伝播する。

### 4.2 ML-02 要件への対応

> Embeddingを取得。サンプルレート・モデル版・正規化を明記。短時間・雑音・同時発話では未確定扱いを許容。

- Embedding 結果のメタデータにサンプルレート・モデル版・正規化方式を含める（Section 2.3）。
- 以下の条件では Embedding 結果の speakerId を `UNKNOWN` とし、無理なクラスタリングを行わない:
  - 発話区間が閾値未満（具体的な ms 値は [UNKNOWN]、PoC で校正）
  - SNR が極端に低い（雑音優位）
  - 複数話者の同時発話が疑われる（VAD 区間内の Embedding 分散が大きい等）
- `UNKNOWN` は有効な結果状態であり、エラーではない。

---

## 5. Isolate 分離

### 5.1 アーキテクチャ概要

```
[Recording Isolate] --(owned buffer copy)--> [BoundedQueue] --> [ML Worker Isolate]
     (OS audio thread)                          (Core 契約)       (VAD / Embedding)
          |                                                           |
          v                                                           v
    Strict realtime path                                         sherpa-onnx 推論
    (Native write + enqueue only)                                (Non-realtime)
```

### 5.2 録音 Isolate との分離

- 録音 Isolate（または OS オーディオスレッド）では ML 推論を一切行わない（strict realtime callback 禁止事項、Core 契約 Section 4.2）。
- 録音側は Native メモリへの書き込みと有界キューへの enqueue のみを行い、ML 側の遅延やブロッキングが録音に影響しないようにする。
- ML Worker Isolate は `BoundedQueue` から owned buffer を dequeue し、推論を実行する。

### 5.3 Isolate 間データ転送

- borrowed view を Isolate 間に渡さない（Core 契約 Section 4.1）。ML へ渡すデータは必ず owned コピーとする。
- コピー発生回数をメトリクスとして記録する。
- 具体的なシリアライズ形式（TransferableTypedData vs SendPort 等）は [UNKNOWN]（Core 契約 UKN-03）。PoC で性能比較を実施する。

### 5.4 ML Worker Isolate のライフサイクル

- 起動: ML 機能が有効化された際に専用 Isolate を spawn する。
- 停止: CancellationToken のキャンセルまたは dispose 呼び出しで、現在の推論完了後に Isolate を終了する。
- クラッシュ復旧: ML Worker Isolate が異常終了した場合、`PipelineError` を通知し、必要に応じてアプリ側で再起動を判断する。SDK が自動的に無限再起動ループに入らないようにする。

---

## 6. リソース制御

### 6.1 RES-01 要件への対応

> 低メモリ設定、並列数上限、推論停止・延期。録音を最優先にする。

### 6.2 低メモリ設定

- SDK 初期化時にメモリプロファイル（例: `low`, `default`）を受け取る構成を検討する。
- `low` モードでは:
  - Embedding 抽出を無効化または延期する
  - VAD のバッファサイズを縮小する
  - モデルの同時ロード数を制限する
- NFR-02 の暫定基準（AI <=150MB ピーク RSS 増分）に対する実測値は [UNKNOWN]（未測定）。

### 6.3 並列数上限

- ML Worker Isolate の並列数は 1 を既定とする（直列処理グラフ原則、Core 契約 Section 6.2）。
- 複数モデルの同時推論が必要な場合でも、Isolate 数を増やすのではなくキューで直列化する。
- 並列数上限を設定可能とし、アプリ側で制御できるようにする。

### 6.4 推論停止・延期

- `BoundedQueue` が満杯になった場合、ドロップポリシー（`dropOldest`, `dropNewest`, `reject`）に従う（Core 契約 Section 7.1）。
- ML 推論の負荷が高い場合、アプリからの指示で推論を一時停止できる API を提供する。
- 停止中は原音データをそのまま通過させ、VAD/Embedding 結果なしで動作を継続する。

### 6.5 録音優先ポリシー

- 録音 Isolate と ML Worker Isolate の間でリソース競合が発生した場合、常に録音を優先する。
- ML 処理が遅延しても録音キューの消費速度に影響を与えないよう、Isolate 分離と有界キューで構造的に保証する。
- 温度・電力・端末制約に応じた動的制御（RES-02）は P1 スコープとし、P0 では静的なプロファイル設定に留める。

---

## 7. 話者クラスタリング・ID 統合（P1 設計スケッチ）

### 7.1 スコープと制約

- ML-03 / ML-04 要件は P1 スコープである。本章は設計スケッチ（概要レベル）のみを提供し、P0 実装の対象外とする。
- セッションを跨ぐ恒久話者 ID は初期対象外（session-scoped のみ）。

### 7.2 ML-03: チャンク間話者 ID 統合

- **入力:** 各チャンク間で生成された Embedding ベクトルと暫定 speakerId のリスト。
- **用語定義:** must-link は「この2区間は同一話者である」という制約、cannot-link は「この2区間は同一話者であってはならない」という制約を指す。
- **類似度閾値:** コサイン類似度等の閾値を用いて同一話者を判定する。閾値の具体的数値は [UNKNOWN]（PoC で校正）。
- **cannot-link 制約:** 時間的に重複する区間ペアは同一話者ではあり得ないため（同一人物が同時に2箇所で発話しない）、それらのペアに cannot-link 制約を張る。これにより、重複発話区間が同一クラスタへ誤統合されることを防ぐ。
- **曖昧時の扱い:** 類似度が閾値付近で不確実な場合、統合せずに新たな UNKNOWN 話者として保持する。誤った統合（異なる話者を同一とすること）を避けることを優先する。
- **revision:** 再統合時には revision 番号をインクリメントし、過去の統合結果を上書きせずに追跡可能にする。

### 7.3 ML-04: ローカル話者分離（Diarization）

- **目標:** 2/4/8/10/15/20人規模での話者分離。同時発話を分けて DER/JER を評価する。
- **対応上限:** モデルの能力上限を公開し、それを超える話者数の場合は精度劣化を通知する。
- **評価指標:** DER（Diarization Error Rate）、JER（Jaccard Error Rate）。collar 条件・overlap 条件を明示する。
- **実装方針:** Dart 独自のクラスタリングアルゴリズム + OSS Embedding モデルの組み合わせを想定。pyannote.audio は REJECT（オンデバイス非対応）のため使用しない。
- **RTF / RSS / 精度:** 全て [UNKNOWN]（未測定）。

---

## 8. sherpa-onnx の供給網リスク

### 8.1 unverified uploader 問題

- pub.dev の `sherpa_onnx` パッケージは "unverified uploader" として表示されている（OSS 監査レポート Section 4）。
- これは k2-fsa/sherpa-onnx リポジトリの公式配布物であることが pub.dev 上で暗号学的に検証されていないことを意味する。
- **リスク:** 第三者によるパッケージ乗っ取り、改変されたバイナリの配布。

### 8.2 PoC で確認すべき事項

OSS 監査レポート Section 6 の優先順に従い、以下を確認する:

1. **リポジトリ内 `flutter/` ディレクトリと pub.dev パッケージのソース一致確認:** GitHub リポジトリのタグ付きリリースからビルドした成果物と、pub.dev から取得したパッケージのハッシュを照合する。
2. **署名・ハッシュ検証:** pub.dev パッケージに含まれるネイティブバイナリ（.so, .dylib, .a）のリポジトリ側成果物との一致確認。
3. **推移依存の ONNX Runtime バージョン:** `dart pub deps` とネイティブバイナリの version 文字列から、同梱されている ONNX Runtime のバージョンを特定し、MSRC/GitHub Security Advisories の CVE（CVE-2025-21404, 21405, 32709 等、二次情報のため一次確認 NOT_RUN）と照合する。
4. **同梱モデルの重みライセンス:** sherpa-onnx が配布する変換済み ONNX モデルの出所とライセンス継承を確認する。上流 Silero VAD が MIT でも、sherpa による変換物の配布条件は独立に検証する必要がある（OSS 監査レポート Section 3 注記）。

### 8.3 緩和策の設計方針

- 上記確認が完了するまで、sherpa-onnx を本番依存に組み込まない。
- 確認完了後も、アプリ側で pub.dev 経由ではなくリポジトリ直ビルドのバイナリを使用する選択肢を残す。
- SBOM に sherpa-onnx およびその推移依存（ONNX Runtime 等）を記録する。

---

## 9. 提案書 v0.1 との差分・矛盾・要件漏れ

### 9.1 「P0最優先」の位置づけ明確化

- 提案書 v0.1 Section 3.2 で sherpa-onnx を「P0最優先PoC」と記載している。OSS 監査レポート Section 5 が指摘する通り、これは **PoC の優先度** であり、**採用承認ではない**。
- 本設計書ではこの点を全セクションで徹底し、「P0 実装で sherpa-onnx を使う」ではなく「P0 PoC で sherpa-onnx を最優先で評価する」という表現に統一する。

### 9.2 正式採用可能な AI/ML 依存がゼロである現状

- 提案書 v0.1 Section 4 の機能方針表では VAD/Embedding を P0 に配置しているが、OSS 監査の結果、現時点でハードゲートを完全通過した AI/ML 依存は存在しない。
- **矛盾ではないが前提条件付き:** P0 実装着手の条件として「採用する全依存がハードゲート合格」（提案書 Section 10 第5項）が明記されているため、PoC でゲートが解消されない限り P0 本実装には進めない。本設計書はこのゲート条件を反映している。

### 9.3 要件漏れ・補足

| 項目 | 提案書 v0.1 | 本設計書の扱い |
|---|---|---|
| モデル digest 検証の具体的アルゴリズム | ML-01 で「ハッシュ不一致」と言及 | SHA-256 hex を暫定案として提示。Core 契約の inputDigest と整合。 |
| Embedding の session-scope 制約 | Section 5.1 SpeakerResult で言及 | Section 2.4 でモデル版固定・混在禁止として具体化。 |
| VAD 失敗時のフォールバック先 | 暗黙に「録音継続」 | Section 4.1 で「原音バイパス」として明示。 |
| 3GB 端末での Embedding 延期条件 | Section 12 で言及 | Section 6.2 の low メモリプロファイルで対応設計。 |

### 9.4 差分なしの確認事項

- ML-01 ~ ML-04 の要件定義は提案書と整合。
- データ契約（時間軸、半開区間、streamId/formatRevision）は Core 契約と整合。
- Isolate 分離方針は CLAUDE.md の厳格ルールと整合。

---

## 10. 未決事項

| ID | 項目 | 状態 | 備考 |
|---|---|---|---|
| ML-UKN-01 | sherpa-onnx の実働権限者 >=2 の立証 | [UNKNOWN] | OSS 監査 #1。PoC で GitHub API により merged_by を集計。 |
| ML-UKN-02 | sherpa-onnx 同梱モデルの重みライセンス | [UNKNOWN] | OSS 監査 #2。個別モデルカード確認必須。 |
| ML-UKN-03 | 同梱 ONNX Runtime のバージョンと CVE 照合 | [UNKNOWN] | OSS 監査 #3。二次情報ベースの CVE 番号は一次確認 NOT_RUN。 |
| ML-UKN-04 | pub.dev sherpa_onnx の unverified uploader 解消 | [UNKNOWN] | OSS 監査 #4。リポジトリとのハッシュ照合が必要。 |
| ML-UKN-05 | Embedding モデルの最終選定 | [UNKNOWN] | WeSpeaker は POC_ONLY。他の候補も含め PoC で比較評価。 |
| ML-UKN-06 | VAD 確度閾値の最適値 | [UNKNOWN] | 評価セットでの実験が必要。暫定値を PoC で設定。 |
| ML-UKN-07 | Embedding 類似度閾値（話者統合用） | [UNKNOWN] | P1 スコープ。評価セットでの校正が必要。 |
| ML-UKN-08 | 短時間発話の「短時間」の具体的定義 | [UNKNOWN] | 何 ms 未満を UNKNOWN とするか。モデル・言語依存。 |
| ML-UKN-09 | Isolate 間シリアライズ形式の選定 | [UNKNOWN] | Core 契約 UKN-03 と同一。TransferableTypedData vs SendPort の比較。 |
| ML-UKN-10 | RTF / RSS の実測値 | [UNKNOWN] | 全項目で未測定。実機ベンチマーク後に記録する。 |
| ML-UKN-11 | Diarization の DER / JER 実測値 | [UNKNOWN] | P1 スコープ。評価セット整備後に測定。 |
| ML-UKN-12 | Android 32bit 対応 | [UNKNOWN] | 提案書 Section 2.3 で暫定検証範囲外。 |
| ML-UKN-13 | モデルロードのタイムアウト値 | [UNKNOWN] | 大容量モデルのロード時間上限。端末性能依存。 |
| ML-UKN-14 | strict realtime path の静的解析ルール | [UNKNOWN] | Core 契約 UKN-01 と同一。 |

---

## 11. ライセンス・モデル供給方法まとめ

### 11.1 コードライセンス

| 依存 | ライセンス | ハードゲート |
|---|---|---|
| sherpa-onnx | Apache-2.0 | G6 UNKNOWN → POC_ONLY |
| Silero VAD | MIT | G6 PASS（下限2名） |
| ONNX Runtime（推移依存） | MIT | 単独追加しない |

### 11.2 モデル重みライセンス

| モデル | ライセンス | 再配布 | 備考 |
|---|---|---|---|
| Silero VAD 重み | MIT | 可 | sherpa 経由の変換物は別途確認必要（ML-UKN-02） |
| sherpa-onnx 同梱モデル群 | モデル毎に異なる | UNKNOWN | 個別確認必須 |
| WeSpeaker ckpt | Apache-2.0 とされる | UNKNOWN | 個別 ckpt 未確認、SDK バンドル不可 |

### 11.3 モデル供給方法

- SDK にはモデルファイルを同梱しない。
- ホストアプリがアセットまたはファイルシステム上に配置し、初期化時にパスを渡す。
- パスに加えて期待 digest を渡し、SDK 側で検証する。

---

## 12. 検証計画（PoC 向け）

### 12.1 静的検証

```bash
dart analyze packages/schnee_audio_ml
dart format --output=none --set-exit-if-changed packages/schnee_audio_ml
```

### 12.2 テスト

```bash
dart test packages/schnee_audio_ml
```

- 外部通信 0 件を確認する（NFR-08）。
- モデル未配置・digest 不一致・OOM の各エラーパスをユニットテストで網羅する。
- CancellationToken 連携のテストを含む。

### 12.3 実機検証（PoC 段階で実施）

- Android ARM64 / iOS ARM64 実機で sherpa-onnx ビルド成功を確認する。
- VAD 推論の RTF / RSS を計測する（結果は [UNKNOWN]、計測後に記録）。
- Embedding 抽出の RTF / RSS を計測する（同上）。
- 録音パイプラインとの同時実行で録音欠落 0 を確認する（NFR-01）。

---

## 13. Core 契約への追加提案（Lane 1 への依頼事項）

本設計書を作成する過程で、Core 契約に以下のエラー型の追加が必要と判明した。Core 契約の変更は core-dev の担当であるため、提案として記録する。

| 提案エラー型 | 親クラス | 用途 |
|---|---|---|
| `ModelNotPlacedError` | `SchneeAudioError` | モデルファイル未配置 |
| `ModelDigestMismatchError` | `DataIntegrityError` | モデルハッシュ不一致 |

`ModelNotPlacedError` / `ModelDigestMismatchError` は SDK 自身が定義する構造化エラーであり、ML-01 要件（モデル未配置・ハッシュ不一致・OOM を明示し録音を継続）を満たすため、`schnee_audio_ml` の公開 API に含める。アプリがこれらの状態を機械的に区別できるようにするためである。「公開 API に第三者 OSS の型を露出させない」ルール（CLAUDE.md）は sherpa-onnx / ONNX Runtime 等の第三者型に適用されるものであり、SDK 自身が開発した本エラー型には該当しない。

エラーにはエラーコード・モデルパス（秘匿要件に注意）・期待/実測 digest の先頭 N 桁等の診断情報を含める。digest 全文をログやエラーメッセージに出力するとモデル識別子が漏洩する可能性があるため、NFR-08（ログ秘匿）との整合上、digest は先頭 N 桁のみ記録し全文は出力しない。
