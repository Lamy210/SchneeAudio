# SchneeAudio Mobile Audio I/O 設計書

- 版: v0.2-draft
- 対象: `packages/schnee_audio_flutter`
- 依存: `schnee_audio_core`（Lane 1 確定契約）
- 担当: mobile-dev (Lane 3)
- 状態: 設計ドキュメント（`schnee_audio_flutter` は planned・未作成。接続方式は ADR-009 承認待ち）

> **注記:** 本書が引用する OSS 監査判定（oss-audit-dsp-system.md / oss-audit-ai-ml.md）は暫定値であり、一次証跡取得後に確定する。

## 1. 概要

本文書は Android / iOS における録音・再生・セッション管理・障害復旧のプラットフォーム実装設計を定義する。提案書 v0.1 の IO-01, IO-02, NFR-01, NFR-08 および core-contracts.md の全契約に従う。

**原則:**
- P0 では OS 公式 API（Android `AudioRecord`, iOS `AVAudioEngine`）を使用する。Oboe は P1 低遅延要件確認後の検討とする（oss-audit-dsp-system.md Section 4 結論と一致）（暫定判定、一次確認 NOT_RUN）。
- 録音の欠落を隠さない。オーバーラン・中断・デバイス変更は明示イベントとして Dart 側へ通知する。
- strict realtime callback 内では Dart ヒープアロケーション・同期 I/O・推論を行わない（core-contracts.md Section 4.2）。
- 外部通信を追加しない。モデル自動ダウンロードもしない。

---

## 2. Android 録音

### 2.1 AudioRecord の構成

| パラメータ | P0 既定値 | 備考 |
|---|---|---|
| サンプルレート | 16000 Hz | DSP-01 の 16/24/48kHz 変換前提。端末ネイティブレートは [UNKNOWN] |
| チャネル構成 | `AudioFormat.CHANNEL_IN_MONO` | P0 はモノラル。ステレオは channelCount=2 で拡張可能 |
| オーディオフォーマット | `AudioFormat.ENCODING_PCM_16BIT` | core-contracts.md pcmInt16 に対応。Float32 は API 23+ で利用可能だが P0 では Int16 を既定 |
| オーディオソース | `MediaRecorder.AudioSource.VOICE_RECOGNITION` | AGC/NS を OS が無効化するソース。マイク生データ取得に適する |

**バッファサイズ計算:**
- `AudioRecord.getMinBufferSize(sampleRate, channelConfig, audioFormat)` で OS 最小値を取得する。
- 実際のバッファサイズは最小値の 2〜4 倍とし、読み取りスレッドのスケジューリングジッタに耐える余裕を持たせる。
- バッファサイズ（バイト） = `frameCount * channelCount * bytesPerSample`。frameCount は sampleRate と希望するコールバック周期から算出する（例: 16kHz, 20ms 周期 = 320 frames = 640 bytes for Int16 mono）。
- 有界リングバッファ（core-contracts.md Section 7.2）の容量は、この Native バッファサイズの N 倍（N は PoC で校正）とする。

### 2.2 バックグラウンド録音と Foreground Service (FGS)

Android 11 (API 30) 以降、バックグラウンドでのマイクアクセスには Foreground Service が必須である。

| 項目 | 設計 |
|---|---|
| FGS タイプ | `ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE`（API 29+） |
| 通知 | 録音中は常駐通知を表示。アプリが通知チャネルと文言を提供する |
| パーミッション | `RECORD_AUDIO`（runtime permission） + `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MICROPHONE`（API 34+） |
| バッテリー最適化 | SDK は要求しない。アプリが `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` を判断する |
| プロセス終了 | OS による FGS 強制停止時はチェックポイントから復旧（Section 6 参照） |

**制約:**
- Android 14 (API 34) 以降、FGS の microphone タイプには追加の宣言が必要。targetSdkVersion に応じた manifest 対応をアプリ側に要求する。
- Doze モード進入時の録音継続性は [UNKNOWN]。実機検証が必要。

### 2.3 権限モデル

SDK は権限リクエスト UI を提供しない。アプリが `RECORD_AUDIO` runtime permission を取得済みであることを前提とする（IO-01「権限取得済み端末からの PCM 取り込み」）。

- 権限未取得で `AudioRecord` 初期化に失敗した場合、構造化エラー（`SchneeAudioError` 派生）を返す。
- 録音中に権限が取り消された場合（Android 12+）、`AudioRecord.OnRecordingStoppedListener` または読み取りエラーで検知し、gap イベントを発行して停止する。

---

## 3. iOS 録音

### 3.1 AVAudioEngine の構成

| パラメータ | P0 既定値 | 備考 |
|---|---|---|
| エンジン | `AVAudioEngine` | inputNode → tap で PCM 取得 |
| フォーマット | `AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)` | core-contracts.md pcmInt16 に対応 |
| tap バッファサイズ | 4096 frames（PoC で校正） | `installTap(onBus:bufferSize:format:block:)` |

**注意:** iOS の `AVAudioEngine` inputNode は Float32 がネイティブである。Int16 指定時に OS 内部で変換が発生する可能性がある。P0 では core-contracts.md の pcmInt16 契約に従い Int16 を指定するが、実機での変換レイテンシ・精度影響は [UNKNOWN]。Float32 への変更は Core 契約との整合性確認後に判断する。

### 3.2 AVAudioSession カテゴリとモード

| 項目 | 設定 | 理由 |
|---|---|---|
| カテゴリ | `.playAndRecord` または `.record` | 録音のみなら `.record`。P1 再生対応時は `.playAndRecord` |
| モード | `.measurement` | OS の AGC/ノイズ抑制を最小化。VOICE_RECOGNITION 相当 |
| オプション | `.defaultToSpeaker`, `.allowBluetooth` | アプリ要件に応じて設定。Bluetooth マイク使用時は route change 監視必須 |

### 3.3 バックグラウンドオーディオ

- `Info.plist` に `UIBackgroundModes` > `audio` の宣言が必要。SDK は plist を自動変更しない。アプリ側の責務とする。
- バックグラウンド進入時、`AVAudioSession` が active であれば録音は継続する。
- 他アプリがオーディオセッションを奪った場合は割り込み通知で処理する。

### 3.4 割り込み処理

`AVAudioSession.interruptionNotification` を監視する。

| 割り込み種別 | 動作 |
|---|---|
| `.began` | 録音を一時停止。gap イベント開始時刻を記録。Native リングバッファへの書き込みを停止 |
| `.ended` (options に `.shouldResume` あり) | 録音を再開。新しい `formatRevision` で `AudioFormat` を生成。gap イベント終了時刻を記録し Dart 側へ送信 |
| `.ended` (`.shouldResume` なし) | 録音を停止状態へ遷移。アプリに制御を返す |

**デバイス変更（route change）:**
- `AVAudioSession.routeChangeNotification` を監視する。
- Bluetooth 切断、イヤホン抜き差し等で入力デバイスが変わった場合:
  1. 現在のチャンクを閉じる（分割保存）。
  2. `formatRevision` をインクリメントした新しい `AudioFormat` を生成する。
  3. route change イベントを Dart 側へ通知する。
  4. サンプルレートが変更された場合、エンジン再構成を行う。
- 新旧デバイスのクロック差は暗黙に混在させない（core-contracts.md Section 1）。`streamId` は同一でも `formatRevision` が異なるフレーム間の連続性を仮定しない。

---

## 4. Platform Channel 設計

### 4.1 通信方式

| チャネル種別 | 用途 | 方向 |
|---|---|---|
| `MethodChannel` | 制御コマンド（start, stop, pause, resume, configure） | Dart → Native |
| `EventChannel` | 非同期イベント（gap, deviceChange, error, checkpoint） | Native → Dart |
| FFI (`dart:ffi`) | PCM データ転送（高スループットパス） | Native → Dart |

**設計判断:**
- PCM データの Platform Channel 経由シリアライズ（StandardMessageCodec）はコピー回数と GC 圧が高いため、P0 では FFI を第一候補とする。
- 制御系は MethodChannel で十分。頻度が低くペイロードが小さいため。
- EventChannel は gap やデバイス変更など非頻発イベントに使用する。

### 4.2 バッファ受け渡し（Native メモリ → Dart owned コピー）

1. Native のオーディオコールバックが Native 側リングバッファ（C/C++ malloc または Kotlin/Swift の off-heap buffer）に PCM を書き込む。
2. Dart 側の consumer スレッド（Isolate）が FFI 経由でリングバッファからデータを読み取る。
3. 読み取ったデータを `Uint8List` または `Int16List` として Dart ヒープにコピーし、`owned` モードの `AudioFrame` を構築する。
4. Native 側リングバッファの read pointer を atomic に進める。

**所有権移転の詳細は Section 8 を参照。**

### 4.3 シリアライズ

- PCM データ: バイナリそのまま（エンコーディング不要）。core-contracts.md の SampleFormat に従う。
- メタデータ（gap イベント等）: JSON または固定長 C struct。PoC で性能比較する。
- `AudioFormat` 記述子: MethodChannel の Map または FFI struct で Dart 側へ伝達。Dart 側で immutable インスタンスを構築する。

---

## 5. セッション管理

### 5.1 状態遷移

```
[Idle] --(start)--> [Recording]
[Recording] --(pause)--> [Paused]
[Recording] --(stop)--> [Idle]
[Paused] --(resume)--> [Recording]
[Paused] --(stop)--> [Idle]
[Recording] --(interruption)--> [Interrupted]
[Interrupted] --(shouldResume)--> [Recording]
[Interrupted] --(!shouldResume)--> [Idle]
[Recording] --(error)--> [Error]
[Error] --(reset)--> [Idle]
```

| 状態 | 説明 |
|---|---|
| Idle | リソース未確保。AudioRecord/AVAudioEngine 未初期化 |
| Recording | PCM 取り込み中。リングバッファ書き込み有効 |
| Paused | ユーザー明示の一時停止。リングバッファ書き込み停止。sample clock は停止または gap 扱い |
| Interrupted | OS 割り込みによる強制一時停止。gap イベント発行 |
| Error | 回復不能エラー。リソース解放後 Idle へ遷移可能 |

### 5.2 割り込み時の動作

| 割り込み要因 | Android | iOS | 共通動作 |
|---|---|---|---|
| 着信 | AudioManager.AUDIOFOCUS_LOSS_TRANSIENT | interruptionNotification .began | Paused/Interrupted へ遷移、gap 記録 |
| 通話終了 | AUDIOFOCUS_GAIN | interruptionNotification .ended | shouldResume 判定後に再開 |
| Bluetooth 切断 | BroadcastReceiver (ACTION_ACL_DISCONNECTED) | routeChangeNotification | formatRevision++、チャンク分割 |
| 他アプリ音声 | AUDIOFOCUS_LOSS / LOSS_TRANSIENT | interruptionNotification | ポリシーはアプリ指定。SDK はデフォルトで一時停止 |

### 5.3 formatRevision インクリメント条件

以下の場合に `formatRevision` を 1 増加させた新しい `AudioFormat` を生成する:
- 入力デバイスの物理的変更（Bluetooth 接続/切断、有線イヤホン抜き差し）
- OS によるサンプルレート強制変更（iOS の route change 等で発生し得る）
- 割り込みからの復帰（clock 不連続の可能性）
- アプリからの明示的なフォーマット変更要求

`streamId` はセッション内で維持する。`formatRevision` が異なるフレーム間の連続性は仮定しない（core-contracts.md Section 2.2）。

---

## 6. 長時間録音と分割保存

### 6.1 チャンク分割戦略

IO-02「連続録音をディスクへ分割保存」を満たすための設計。

| パラメータ | 既定値（案） | 根拠 |
|---|---|---|
| 最大チャンク時間 | 5 分 | メモリ消費と復旧粒度のバランス。PoC で校正 |
| 最大チャンクサイズ | 約 9.6 MB（16kHz, Int16, mono, 5分） | 計算値。実測で確認 |
| 分割トリガー | 時間 or サイズの先に達した方 | - |
| ファイル命名 | `{streamId}_{chunkIndex}_{startPosition}.pcm.tmp` | tmp 拡張子は未完了を示す |

### 6.2 チェックポイント

- チャンク完了時にチェックポイントファイル（JSON またはバイナリ）を更新する。
- チェックポイント内容: `streamId`, `lastCompletedChunkIndex`, `lastStartPosition`, `lastEndPosition`, `formatRevision`, `timestamp`。
- チェックポイント更新は atomic write（temp ファイルへ書き込み後 rename）で行う。

### 6.3 Atomic Rename による復旧

1. チャンク書き込み中は `.tmp` 拡張子で保存する。
2. チャンク完了時、最終バイト数の検証を行い、正常なら `.tmp` を除去して正式ファイル名へ rename する。
3. プロセス強制終了後の再起動時:
   - チェックポイントファイルを読み取り、最後に完了したチャンクを確認する。
   - `.tmp` が残存するチャンクは不完全とみなし、破棄またはアプリに報告する。
   - 最後の完了チャンクの次の index から録音を再開する。
   - 不完全チャンクの区間は gap として TimeMap に記録する。

### 6.4 ストレージ不足時の動作

- 書き込み前に空き容量を確認する（提案書 v0.1 Section 8「事前容量確認」）。
- 空き容量が閾値（[UNKNOWN] 具体的な閾値は PoC で決定）を下回った場合:
  1. `ResourceExhaustedError`（core-contracts.md Section 5.1）を発行する。
  2. 現在のチャンクを atomic rename で保護する。
  3. 録音を Paused または Error 状態へ遷移する。
  4. 部分ファイルは削除せず保持する（提案書 v0.1「部分ファイルを保護」）。
- ストレージ不足によるデータ欠落も gap イベントとして通知する。

---

## 7. 欠落検出と通知

### 7.1 オーバーラン / アンダーランの検出

| プラットフォーム | 検出方法 |
|---|---|
| Android | `AudioRecord.read()` の戻り値が `ERROR_INVALID_OPERATION` または期待バイト数未満の場合。`AudioRecord.OnRecordPositionUpdateListener` の period ずれ |
| iOS | `AVAudioEngine` の tap block で `AVAudioTime` の不連続を検出。`AVAudioSession.silenceSecondaryAudioHintNotification` は参考情報 |
| 共通 | Native リングバッファの write pointer が read pointer を追い越した場合（オーバーラン） |

### 7.2 Gap イベント

欠落が検出された場合、以下の情報を含む gap イベントを EventChannel 経由で Dart 側へ通知する:

| フィールド | 型 | 説明 |
|---|---|---|
| `streamId` | String | 対象ストリーム |
| `formatRevision` | int | 欠落発生時のリビジョン |
| `expectedStart` | int (64bit) | 期待された開始 sample position |
| `actualStart` | int (64bit) | 実際に受信した次の sample position |
| `gapLength` | int (64bit) | 欠落サンプル数（actualStart - expectedStart） |
| `reason` | enum | overrun, interruption, deviceChange, storageFull, permissionLost, processKill |
| `timestamp` | int | OS クロックタイムスタンプ（診断用） |

### 7.3 録音欠落を隠さない設計

- gap をゼロフィルや補間で埋めることはしない。
- TimeMap の `gapBefore` フィールドに欠落長を記録し、派生処理が gap を跨ぐ操作を安全に行えるようにする（core-contracts.md Section 3.1）。
- キュー飽和時もドロップポリシーに従い、未通知ドロップを禁止する（core-contracts.md Section 7.1）。
- 提案書 v0.1 NFR-01「通常動作の欠落0、割り込み時は欠落と理由を記録」に従う。「欠落0」は目標であり、実機未確認のため保証とはしない。

---

## 8. Strict Realtime Callback 制約

### 8.1 Native Callback 内での禁止事項

core-contracts.md Section 4.2 に基づき、OS のオーディオスレッド（Android AudioRecord read loop, iOS AVAudioEngine tap block）から呼ばれる関数で以下を禁止する:

| 禁止事項 | 理由 |
|---|---|
| Dart ヒープアロケーション | GC トリガによる不定遅延 |
| 同期 I/O（ファイル書き込み、ネットワーク） | ブロッキングによるオーディオグリッチ |
| ML 推論呼び出し | 計算量不定、メモリ確保を伴う |
| ロック取得（Mutex, Semaphore 待機） | デッドロック・優先度逆転 |
| printf / NSLog 等のデバッグ出力 | 同期 I/O に準ずる |
| Objective-C / Swift の autorelease pool を超えるオブジェクト生成（iOS） | メモリ管理の不定遅延 |

### 8.2 Native Callback で許可される操作

- Native メモリ（事前に確保したリングバッファ）への PCM 書き込み。
- リングバッファ write pointer の atomic 更新。
- オーバーランカウンタの atomic インクリメント。
- 固定長フラグ（停止要求等）の atomic 読み取り。

### 8.3 Native → Dart のデータ転送パス

```
[OS Audio Thread]
    ↓ (PCM write, atomic pointer update)
[Native Ring Buffer (C/C++ malloc or platform off-heap)]
    ↓ (FFI read, copy to Dart heap)
[Dart Consumer Isolate]
    ↓ (AudioFrame construction)
[BoundedQueue / Pipeline]
```

- OS Audio Thread と Dart Consumer Isolate は別のスレッド/アイソレートで動作する。
- Native Ring Buffer は producer-consumer パターンで lock-free に動作させる。
- Dart 側の読み取りはポーリングまたは FFI からのシグナル（Semaphore 等、ただし Dart 側でのみ待機）で駆動する。

---

## 9. バッファ所有権

### 9.1 Native コールバックでの Borrowed View

- OS Audio Thread が提供するバッファ（Android の `read()` 先配列、iOS の `AVAudioPCMBuffer`）は borrowed view として扱う。
- このバッファへのポインタを Dart 側へ直接渡さない。コールバックスコープ終了後に OS が再利用・解放するため。
- Native Ring Buffer への memcpy が完了した時点で borrowed view としての役割は終了する。

### 9.2 Dart 側への所有権移転タイミング

1. Dart Consumer Isolate が Native Ring Buffer から FFI 経由でデータを読み取る。
2. `Uint8List` / `Int16List` / `Float32List` として Dart ヒープにコピーする（core-contracts.md Section 2.3 の TypedData）。
3. コピー完了後、この TypedData を `data` フィールドに持つ `AudioFrame` を `owned` モードで構築する。
4. `owned` フレームは BoundedQueue に enqueue され、パイプライン下流へ転送される。
5. dispose 呼び出しで Dart ヒープ上のバッファは GC 対象となる。二重解放防止のため dispose は冪等にする（core-contracts.md Section 4.1）。

### 9.3 コピー計測

- Native Ring Buffer → Dart ヒープのコピー発生ごとにカウンタをインクリメントする。
- コピー byte 数の累計をメトリクスとして記録する（提案書 v0.1 OPT-03「入力/出力byte数の計測」）。
- Isolate 間転送が必要な場合、`TransferableTypedData` を使用するが、追加コピーが発生する点を計測に含める（core-contracts.md UKN-03）。

---

## 10. 再生（P1）

P0 では録音を優先する。再生は P1 として概要のみ定義する。

### 10.1 Android AudioTrack

- `AudioTrack.Builder` でストリームタイプ、サンプルレート、チャネル、フォーマットを設定する。
- モードは `MODE_STREAM` を使用する（長時間再生対応）。
- `AudioTrack.write()` で PCM データを書き込む。書き込みスレッドはオーディオスレッドと分離する。
- 再生位置の取得: `getPlaybackHeadPosition()` で sample frame index を追跡し、Core の時間軸と整合させる。

### 10.2 iOS AVAudioEngine 再生

- `AVAudioPlayerNode` を `AVAudioEngine` に接続し、`scheduleBuffer` で PCM バッファをキューイングする。
- フォーマットは録音時と同じ `AVAudioFormat` を使用する。
- 再生中の割り込みは録音と同様に `interruptionNotification` で処理する。

### 10.3 Oboe の低遅延要件時の位置づけ

- oss-audit-dsp-system.md の判定通り、Oboe は P1 で ADOPT 済みの候補である（暫定判定、一次確認 NOT_RUN）。
- 双方向リアルタイム通信（音声対話など）で AudioRecord/AudioTrack の往復遅延が要件を満たさない場合に Oboe へ切り替える。
- Oboe 採用時は NDK ビルドと CMake 統合が必要。Dart FFI 経由で C++ API を呼び出すか、Kotlin ラッパーを経由するかは [UNKNOWN]（PoC で評価）。
- Oboe 使用時も strict realtime callback 制約（Section 8）は同一に適用する。

---

## 11. 提案書 v0.1 との差分・矛盾・要件漏れ

### 11.1 差分

| 項目 | 提案書 v0.1 | 本設計書 | 差分の理由 |
|---|---|---|---|
| Platform Channel vs FFI | 「Platform Channel 実装」（oss-audit Section 4 表）（暫定判定、一次確認 NOT_RUN） | PCM 転送は FFI 優先、制御は MethodChannel | PCM データのシリアライズコスト回避。提案書の「Platform Channel」は広義の Native 連携と解釈 |
| iOS Float32 vs Int16 | 明記なし | Int16 を既定、Float32 変換の影響は [UNKNOWN] | core-contracts.md pcmInt16 契約への準拠 |

### 11.2 矛盾

- 提案書 v0.1 Section 4 のアーキテクチャ表で `schnee_audio_flutter` は「必要時FFI」と記載されているが、strict realtime callback 制約と高スループット PCM 転送を両立するには FFI が事実上必須となる。「必要時」ではなく「P0 で FFI 使用」と明確化する必要がある。これは Core 契約の変更ではなく実装方針の具体化である。本差分は ADR-009（docs/adr/adr-009-ffi-direct-usage.md, Status: proposed）として記録済み。提案書 v0.2 改訂時に反映する。

### 11.3 要件漏れ

| 漏れ | 説明 |
|---|---|
| Android AudioFocus 管理の詳細 | 提案書は「割り込み対応は必須」と述べるが、AUDIOFOCUS_GAIN/LOSS の具体的なポリシ（duck か pause か stop か）はアプリ委譲とすべき。本設計書で方針を追記 |
| iOS AVAudioSession の secondary audio | `silenceSecondaryAudioHintNotification` の扱いが未定義。P0 では参考情報とし、強制アクションは取らない |
| サンプルレートの端末ネイティブ対応 | 16kHz 固定を既定としたが、端末によっては非対応レートで AudioRecord 初期化が失敗する可能性がある。フォールバック戦略は [UNKNOWN] |

---

## 12. 未決事項

| ID | 項目 | 状態 | 解消手順 |
|---|---|---|---|
| MOB-UNK-01 | Android 端末ごとのネイティブサンプルレート対応状況 | [UNKNOWN] | 実機マトリクステスト |
| MOB-UNK-02 | iOS AVAudioEngine での Int16 指定時の内部変換レイテンシ | [UNKNOWN] | 実機測定 |
| MOB-UNK-03 | Android Doze モード進入時の FGS 録音継続性 | [UNKNOWN] | 実機テスト（API 30〜34） |
| MOB-UNK-04 | Native Ring Buffer の最適な容量とオーバーラン閾値 | [UNKNOWN] | PoC で負荷試験 |
| MOB-UNK-05 | FFI 経由の Dart Consumer Isolate 駆動方式（ポーリング vs セマフォ） | [UNKNOWN] | 性能比較 |
| MOB-UNK-06 | Oboe 採用時の Dart FFI 直接呼び出し vs Kotlin ラッパー経由 | [UNKNOWN] | P1 PoC で評価 |
| MOB-UNK-07 | Android 32bit (armeabi-v7a) 対応要否 | [UNKNOWN] | 提案書 v0.1 Section 2.3「暫定検証範囲 ARM64」とあるが、市場要件で判断 |
| MOB-UNK-08 | チャンク分割の最大時間の最適値 | [UNKNOWN] | ストレージ I/O 性能と復旧粒度の実測で決定 |
| MOB-UNK-09 | strict realtime path の静的解析ルール | [UNKNOWN] | core-contracts.md UKN-01 と同一。Lane 1 と連携 |
| MOB-UNK-10 | TransferableTypedData vs SendPort の Isolate 間通信性能 | [UNKNOWN] | core-contracts.md UKN-03 と同一 |

**実機未確認事項の扱い:**
上記 [UNKNOWN] 項目について、実機での確認前に性能・音質・欠落0を主張しない（CLAUDE.md チームルール第5条、提案書 v0.1 Section 12）。検証結果は PASS / FAIL / NOT_RUN / BLOCKED / UNKNOWN の語彙で記録する。

---

## 付録 A. 検証計画（P0 PoC 向け）

| テスト項目 | 対象プラットフォーム | 検証方法 | 合否基準 |
|---|---|---|---|
| 基本録音（5分） | Android, iOS | 実機で AudioRecord/AVAudioEngine 起動→PCM 保存→WAV 再生確認 | 音声が正常に録音されていること |
| 割り込み→復帰 | iOS | 着信シミュレーション→gap イベント確認→再開 | gap イベントが発行され、再開後に formatRevision がインクリメントされること |
| デバイス変更 | Android, iOS | Bluetooth 接続/切断→route change 確認 | formatRevision++ と deviceChange イベント確認 |
| 長時間録音（3時間） | Android, iOS | 連続録音→チャンク分割→チェックポイント→atomic rename 確認 | NFR-01 準拠。欠落があれば理由付き gap 記録 |
| ストレージ不足 | Android, iOS | 空き容量枯渇状態で録音 | ResourceExhaustedError 発行、部分ファイル保護 |
| バックグラウンド録音 | Android (FGS), iOS | アプリをバックグラウンドへ→録音継続確認 | 欠落なく継続すること |
| FFI 転送スループット | Android, iOS | Native→Dart のコピー byte 数/秒を計測 | 16kHz Int16 mono (32KB/s) を安定して超えること |
| リングバッファオーバーラン | Android, iOS | Dart consumer を意図的に遅延させオーバーラン誘発 | gap イベント発行、未通知ドロップなし |

---

*本設計書は2026-12-10時点の core-contracts.md, oss-audit-dsp-system.md, technical-proposal-v0.1.md に基づく。実機ビルド未実施の項目は [UNKNOWN] として記載した。commit / push / branch 変更は行わない。*
