# ADR-009: P0 における Android/iOS 音声 I/O の接続方式（FFI 提案）

- **ID:** ADR-009
- **Status:** proposed
- **日付:** 2026-12-10 JST
- **決裁者:** 人間・未承認
- **注意:** 本 ADR は提案であり、人間承認前は「確定」とみなさない。ADR-004 は本 ADR が承認された場合にのみ接続方式の範囲で改訂される。起票の経緯（manager からの起票依頼）は内部の作業依頼であり、人間承認ではない。

## Context

提案書 v0.1 Section 4 は「必要時FFI」と記載していた。Lane 3 設計書 `docs/design/mobile-audio-io.md` は、strict realtime callback 制約（Core 契約 §4.2: OS オーディオスレッド内で Dart アロケーション・同期IO・推論を禁止）と高スループット PCM 転送の両立を課題とした。

重要な区別: strict realtime 制約が課されるのは **OS オーディオコールバック内**であり、そのコードは接続方式によらず Native 側にある。Platform Channel はコールバック内で使うものではないため、「Platform Channel では制約を満たせない」という主張は論理的不可能性としては正確ではない。Native shim がコールバックからリングバッファへ書き込み、非 realtime 側の Dart consumer が後から受け取る構成は、方式によらず制約を満たし得る。方式の差が出るのは **PCM ドレイン経路のコピー回数・GC・スループット・欠落リスク**であり、これは実測で決めるべき仮説である（遅延・欠落ゼロの実測は現時点で **NOT_RUN**）。

また Android の `AudioRecord` は Java API であり、NDK C/C++ から「直接」呼ぶことはできない。JNI shim（スレッド attach、例外確認、Javaオブジェクト寿命管理）が必要であり、通常の録音は pull 型 `read()` ループである。iOS の AVAudioEngine tap は ObjC/Swift ブロックでありスレッドモデルが異なる。本 ADR の「FFI 直接」とは、OS API を直接呼ぶことではなく、**自作 Native shim の C ABI を Dart FFI で呼ぶ**ことを意味する。

## Decision（提案・承認待ち）

P0 の **PCM データ面**は、Native shim 内のリングバッファから Dart consumer へ FFI で転送する方式を第一候補として PoC で検証する。制御面・イベント面の方式は未確定とし、PoC の実測結果に基づいて決める。

責務分界（提案）:

| 機能 | 責務 | 方式候補 |
|---|---|---|
| OS オーディオスレッドでの PCM 取得 | Native shim | Android: AudioRecord read loop（JNI/Kotlin shim）/ iOS: AVAudioEngine tap |
| strict realtime callback | Native shim のみ | Native memory への書込みと ring buffer enqueue のみ。**OS オーディオスレッドから Dart を呼ばない**（FFI callback 含む） |
| PCM を Dart へ渡す | Dart consumer（非 realtime） | FFI 読み取り。駆動方式（polling / semaphore 等）は PoC で決定 |
| start/stop/configure 等の制御 | 未確定 | MethodChannel か FFI か |
| gap / deviceChange / error / checkpoint イベント | 未確定 | EventChannel か Native callback か |
| 権限・FGS・AVAudioSession 連携 | Native shim + アプリ | manifest / Info.plist / 権限宣言はアプリ責務。SDK は構造化エラーを発行 |

## Alternatives

1. **ハイブリッド:** PCM データ面は FFI、制御面は MethodChannel、イベント面は EventChannel。
2. **全面 FFI:** 制御・イベントも FFI で伝達する（OS audio thread から Dart を呼ばないことが条件）。
3. **Platform Channel + native buffering:** Native thread がリングバッファから Platform Channel で送る（コピー/GC 影響を実測で評価）。
4. **低遅延 API への差し替え（P1）:** Oboe / AAudio / CoreAudio 等。低遅延要件が実機で確認された場合のみ（ADR-004）。

## 承認条件（PoC 実測）

次を実測し、人間が閾値を承認して初めて本提案を accepted とする。

- 3時間相当の転送で欠落・gap の理由付き記録が可能か（NFR-01）
- FFI と Platform Channel ハイブリッドの throughput / コピー回数 / GC 影響
- Dart consumer 駆動方式（polling vs semaphore）の比較
- Native バイナリサイズ増分とビルド時間、ABI 範囲（32bit 対応の可否を含む）
- Android JNI shim / iOS C ABI shim の保守コスト

現時点では遅延・欠落ゼロ・性能はいずれも NOT_RUN / UNKNOWN であり、主張しない。

## Consequences（提案採用時）

### 肯定的影響（仮説。実測未済）

- PCM ドレイン経路のコピーと GC 圧力を下げられる可能性がある。
- 制御面を Platform Channel に残すハイブリッド構成と両立し得る。

### 否定的影響・コスト

- **Native ビルドパイプラインの必須化:** Android NDK (CMake) および iOS Xcode build phase の設定が必須となる。CI/CD の複雑度が増加する。
- **FFI/JNI バインディングの保守コスト:** OS アップデートに伴う追従が必要。ffigen の活用を検討するが手動調整が発生し得る。
- **プラットフォーム固有コードの増加:** Native 層（Kotlin/C++/Swift/ObjC）のユニットテストを別途整備する必要がある。
- **バイナリサイズ増分:** NFR-11 の検証対象とする。

### リスク

- FFI の誤用（メモリリーク、double-free、ABI 不一致）によるクラッシュリスク。Core 契約 Section 4.1 の所有権モデルと二重解放禁止ルールを厳格に適用する。
- Android / iOS の OS バージョン依存による ABI 変化。PoC で実機検証を実施する。

## 根拠文書

| 文書 | 参照箇所 |
|---|---|
| `docs/technical-proposal-v0.1.md` | Section 4「必要時FFI」 |
| `docs/design/mobile-audio-io.md` | Section 11.2（課題設定。結論は本 ADR の提案と整合させるため改訂対象） |
| `docs/design/core-contracts.md` (v0.2-draft) | Section 4.2「Strict Realtime Callback 禁止事項」 |
| `CLAUDE.md` | 「strict realtime callback で Dart アロケーション・同期 I/O・推論を行わない」 |

## 関連 ADR

- ADR-004: OS公式録音API優先（本提案が承認された場合に接続方式の範囲で改訂される。承認前は改訂されていない）
- ADR-005: PCM・sample clock・TimeMapのデータ契約（FFI 経由で転送されるデータの契約）
