# Lane 3 接続方式非依存契約と PoC 計画

- 版: 2026-12-10
- 位置づけ: 録音・セッション・中断・復旧・バッファ管理のうち、接続方式（FFI/Platform Channel）に依存しない部分の契約と、ADR-009 を決めるための PoC 計画。本書は実装の承認を含まない（ADR-009 は proposed）。

## 1. 接続方式非依存契約（実装済み: Pure Dart モデル）

`schnee_audio_core` の `lib/src/recording/` にモデル実装がある。Native shim はこの契約と同一の意味論を producer 側で満たすこと。

### PcmRingBuffer（`ring_buffer.dart`）

- 固定容量（frames × bytes/frame）のリング。書込みは whole frames のみ。
- 絶対位置（sample frame index）は単調。未読データを上書きした場合は **lost として数え、drain 時に一度だけ報告**する（沈黙ドロップ禁止）。
- oversized write は末尾 capacity 分のみ保持し、lost は「未読超過分」として一意に数える（二重計上しない）。
- format 変更時は `resetPositions()` で破棄量を lost として報告してから位置を 0 に戻す。

### RecordingSession（`recording_session.dart`）

- 状態遷移: `idle → recording ↔ interrupted → stopped`。不正遷移は `StateError`。
- イベント（sealed）: `RecordingStarted` / `FormatChanged` / `GapDetected(lostFrames, atPosition, reason)` / `RecordingInterrupted` / `RecordingResumed` / `RecordingStopped(stats)`。
- `ingest(bytes)`: transport（PoCハーネスまたはプラットフォーム drain）が呼ぶ。overflow 時は `GapDetected(atPosition = 次の未読位置)` を発行。
- 欠落の正本は drain 結果（`lostFramesSinceLastRead`）とし、イベントは通知専用とする。Native側で事前に失われた分は `reportNativeLoss`（hole挿入: バッファ済み位置は維持し、後続フレーム位置がジャンプする）で一本化し、二重計上しない。
- `drain(maxFrames)`: 絶対位置付き `AudioFrame` を返す。overflow 後は位置ジャンプで欠落が可視化される（削除音声の復元は主張しない）。
- `applyFormatChange(newFormat)`: interrupted 中のみ。バッファ内旧フォーマット音声は破棄して Gap として報告し、位置とカウンタを 0 にリセット、新フォーマットのリングに差し替える。
- `stop()`: 最終 `RecordingStats`（written/delivered/lost/gaps）を返す。

producer 側の規約（Native shim が満たすこと）: コールバック/read loop 内では Native memory への書込みとリング enqueue + atomic カウンタのみ。Dart コードは producer スレッドで実行しない。

### Native リング（SPSC、実装済みPoC）

`poc/flutter_recording_poc` の共有Cリングはセッション単位ハンドル（`schnee_ring_create`/`destroy`、defaultハンドル経由のプラグイン連携）を持つSPSCリングである。スロットは `_Atomic` な単語＋seqlockスタンプで二重に保護され、非atomicなメモリアクセスを伴わない（C11データ競合なし）。producerは `schnee_ring_stop_producer` 後に -1 を返し、consumerは残量をdrainできる。所有権: ハンドルは生成側が持ち、destroyはquiescent時のみ。検証: `test/ring_test.c` を ASan/TSan/UBSan で実行し、30万フレームのストレスで順序とloss会計（delivered+lost=written）を確認済み。実機での同時実行は NOT_RUN。

## 2. ADR-009 PoC 計画（ハイブリッド第一候補 vs Channel のみ）

### 構成

- 共通プロデューサ: Native shim（Android Kotlin read loop＋C++リング / iOS Swift tap＋Cリング）＋リング。
- 因子A（ハイブリッド）: PCM は FFI drain。駆動は (a) Timer polling＋短い leaf read と (b) `NativeCallable.listener` 通知を分離して測る。制御は MethodChannel、イベントは EventChannel（メインスレッド post）。
- 因子B（Channel のみ）: 同一リングから EventChannel へ送出。codec は B1=StandardMethodCodec を固定し、任意で B2=BinaryCodec を分離測定。`resizeChannelBuffer` の設定と listener 未登録窓の欠落なしを証明すること。
- Android shim は案A（Kotlin read loop 所有、direct ByteBuffer）を既定とし、C++ JNI read loop（案B）は対照。iOS は hardware format で tap し、変換は下流で行う（tap format 指定の衝突回避）。

### 計測項目

1. 正確性（最優先）: 書込み/受信/記録フレーム数の突合、沈黙ドロップ0、欠落の全件理由付き記録、実フォーマットの記録。
2. レイテンシ分布: enqueue→drain完了の p50/p95/p99/max。
3. スループット余裕: 持続 bytes/s・chunk/s（producerレート比で表現）。
4. リング占有率と watermark。
5. GC圧: アロケーション量・GC回数/pause（Channel側は `shouldProfilePlatformChannels` も併記）。
6. プラットフォーム負荷: CPU%、メインスレッド滞留、フレーム遅延。
7. 安全性: 長時間運転のRSS推移、リーク（CheckJNI等）、crash有無。
8. コスト: ABI別バイナリ増分、ビルド時間、shim LOC。

条件固定: 端末・OS・ABI・ビルド種別・要求フォーマット・チャンクサイズ・録音時間・下流シンクを揃え、A/B交互実行・warmup除外・3回以上の中央値とばらつきを報告。

### 判定手順

合格条件の数値は PoC 開始前に人間が固定する（結果を見て閾値を引かない）。B が全ゲートを余裕付きで満たせば B を採用し、A の優位が誤差内なら単純な方を選ぶ。B が正確性/余裕で落ち A が満たせばハイブリッド。A が安全性で落ちれば性能にかかわらず B。両方落ちればチャンク/リング/駆動方式の反復からやり直す。

### 状態

- 契約モデル（本書§1）: **PASS**（Pure Dart テストで検証）。
- Native shim・実機PoC: **NOT_RUN**（ADR-009承認と実機確保が前提）。

## 3. 証跡（一次情報、2026-12-10 調査）

- Flutter platform channels / native interop / Pigeon / FFI バインディング: https://docs.flutter.dev/platform-integration/platform-channels , https://docs.flutter.dev/interop , https://docs.flutter.dev/interop/bind-native-code
- EventChannel / ChannelBuffers: https://api.flutter.dev/flutter/services/EventChannel-class.html , https://api.flutter.dev/flutter/dart-ui/ChannelBuffers-class.html
- Android AudioRecord / JNI tips: https://developer.android.com/reference/android/media/AudioRecord , https://developer.android.com/ndk/guides/jni-tips
- Apple installTap / WWDC19: https://developer.apple.com/documentation/avfaudio/avaudionode/installtap(onbus:buffersize:format:block:) , https://developer.apple.com/videos/play/wwdc2019/510/
- Dart FFI (NativeCallable / asFunction): https://api.dart.dev/dart-ffi/NativeCallable/NativeCallable.listener.html , https://api.dart.dev/dart-ffi/NativeFunctionPointer/asFunction.html
