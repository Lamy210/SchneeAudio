# ADR-009: P0 における Android/iOS 音声 I/O の接続方式

- **ID:** ADR-009
- **Status:** proposed
- **日付:** 2026-12-10 JST（2026-12-10 再整理）
- **決裁者:** 人間・未承認
- **注意:** 本 ADR は提案であり、人間承認前は「確定」とみなさない。ADR-004 は本 ADR が承認された場合にのみ接続方式の範囲で改訂される。起票・再整理の経緯（manager からの依頼）は内部の作業依頼であり、人間承認ではない。

## Context

strict realtime 制約（Core 契約 §4.2）が課されるのは **producer 側コールバック内**であり、そのコードは接続方式によらず Native 側にある。Platform Channel が論理的に制約を満たせないという主張は正確ではない。方式間の差は **PCM ドレイン経路のコピー回数・GC・スループット・欠落リスク**であり、Flutter 公式ガイダンスとも整合する形で実測で決めるべき仮説である（遅延・欠落ゼロの実測は現時点で **NOT_RUN**）。

用語の正確化（一次情報に基づく）:

- Android `AudioRecord` は pull 型であり、render callback は存在しない。producer は read loop スレッドである。
- iOS の `installTap` ブロックはメインスレッド以外の任意スレッドから呼ばれるが、公式（WWDC19）によれば realtime context ではなく、締切（オーバーラン）を持つスレッドである。render block の realtime 制約（Oboe/AAudio/CoreAudio 等）とは分けて扱う。
- したがって P0 の規約は「producer スレッド規約（コピーと atomic enqueue のみ）」であり、将来の真の realtime レンダコールバック規約とは区別する。

## Decision（提案）

**ハイブリッド構成を第一 PoC 候補とし、Platform Channel のみ構成を同一 PoC の比較対照とする。** 優劣は実測で決める。

```
[Android Kotlin shim / iOS Swift shim]     OS 公式 API を所有
  AudioRecord read loop / AVAudioEngine tap
        │ PCM 書込み（atomic enqueue のみ）
        ▼
[Native リングバッファ（C ABI）]
        │ PCM データ面: FFI（dart:ffi）drain read
        ▼
[Dart consumer Isolate] → owned AudioFrame

制御面: MethodChannel（start/stop/configure。型安全化は Pigeon-over-Channel を検討）
イベント面: EventChannel（gap / deviceChange / error。メインスレッドへ post）
```

責務分界:

| 機能 | 責務 | 方式 |
|---|---|---|
| PCM 取得（producer） | Native shim | Android: Kotlin read loop 所有を既定案とし direct ByteBuffer で C++ リングへ渡す（C++ 所有の JNI read loop は対照）。iOS: hardware format で tap し変換は下流で行う |
| producer スレッド規約 | Native shim | Native memory への書込みとリング enqueue + atomic カウンタのみ。Dart コードは producer スレッドで実行されない |
| PCM を Dart へ渡す | Dart consumer（非 realtime） | FFI drain。駆動方式は (a) Timer polling＋短い leaf read、(b) `NativeCallable.listener` 通知（同期応答を要求しない・送る値は trivially sendable・参照先が callback 完了まで有効）から PoC で選択。`isolateLocal` の他スレッド呼出しは禁止 |
| start/stop/configure | Dart ↔ Native shim | MethodChannel（第一候補） |
| gap / deviceChange / error / checkpoint | Native shim → Dart | EventChannel（メインスレッド post 前提） |
| 権限・FGS・AVAudioSession | Native shim + アプリ | manifest / Info.plist / 権限宣言はアプリ責務。SDK は構造化エラーを発行 |

ビルド: 純 C 資産は Flutter 3.38+ の build hooks（`hook/build.dart`）が第一候補。Kotlin/Swift plugin＋JNI 部分は従来どおり OS ビルド設定が必要。

## Alternatives

1. **ハイブリッド（第一 PoC 候補）:** 上記。PCM のみ FFI、制御・イベントは Platform Channel。
2. **Platform Channel のみ（比較対照）:** Native thread がリングから EventChannel/MethodChannel で送る。採用する場合は ChannelBuffers の `resizeChannelBuffer` 設定と listener 未登録窓での欠落なしの実測証明が必須（既定バッファ1件・FIFO破棄のため）。
3. **全面 FFI:** 制御・イベントも FFI 伝達。producer から Dart を同期的に呼ばない条件付き。
4. **低遅延 API（P1）:** Oboe / AAudio / CoreAudio 等。低遅延要件が実機で確認された場合のみ（ADR-004）。

## 承認条件（PoC 実測）

PoC 開始前に人間が合格条件を数値固定し、本 ADR に記録してから測る（結果を見て閾値を引かない）。

- 正確性（絶対条件）: 沈黙ドロップ0件、欠落は全件理由付き gap として記録可能。実フォーマット値が stream 記述子に記録されること。
- 欠落報告の正本: drain結果（`take_lost`/`lostFrames`）を単一の正本とし、イベントは通知専用とする（同一欠落の二重計上を禁止）。Native側で事前に失われた分は `reportNativeLoss` 相当の経路で一本化する。
- 余裕: 持続 drain レート ≥ producer レート × 人間固定の倍率。
- 遅延: p99 drain 遅延 < リング時間予算（容量÷レート）の人間固定の分数。
- リソース: GC paused・メインスレッド滞留の上限（人間固定）。
- 安全性: リーク・use-after-free・crash があれば性能にかかわらず不採用。
- Platform Channel のみが全ゲートを余裕付きで満たし差がばらつき内なら、単純な方（Channel のみ）を採用する。

現時点では遅延・欠落ゼロ・性能はいずれも NOT_RUN / UNKNOWN であり、主張しない。

## Consequences（提案採用時）

### 肯定的影響（仮説。実測未済）

- PCM ドレイン経路のコピーと GC 圧力を下げられる可能性がある。
- 制御面を Platform Channel に残すため、plugin の保守性は全面 FFI より高い可能性がある。

### 否定的影響・コスト

- **Native ビルドの必須化（部分）:** plugin/JNI 部分は NDK/Xcode 設定が必須。純 C 資産は build hooks により軽減可能。ただし build hooks でリング資産を出す場合は、Dart/FFI と Native producer が同一リング実体を見ること（同一ハンドル/アドレス）を PoC 開始ゲートとして証明する。証明できない場合は OS ビルド単一ライブラリ方式（Android `.so`、iOS 静的リンク）を既定とする。
- **FFI/JNI バインディングの保守コスト:** OS アップデート追従、ffigen 生成物の版管理（移行期の不整合に注意）。
- **プラットフォーム固有コードの増加:** Kotlin/Swift/C++ shim のユニットテストを別途整備する。
- **バイナリサイズ増分と ABI 行列:** NFR-11 の検証対象。32bit 対応の可否は未確定。

### リスク

- FFI 誤用（リーク、double-free、ABI 不一致、view 寿命）。Core 契約 §4.1 の所有権モデル（owned のみ Isolate 越境）を厳格に適用する。
- ハイブリッドが不利になる条件: Channel のみで全ゲートを満たす場合、メモリ安全性を確保できない場合、ビルド/配布制約、保守体制不足、複数 FlutterEngine 前提。

## 根拠文書

| 文書 | 参照箇所 |
|---|---|
| `docs/technical-proposal-v0.1.md` | Section 4「必要時FFI」 |
| `docs/design/mobile-audio-io.md` | 録音I/O設計（本 ADR 承認時に整合改訂） |
| `docs/design/lane3-contracts-and-poc.md` | 接続方式非依存契約と PoC 計画 |
| `docs/design/core-contracts.md` (v0.2-draft) | Section 4.2 strict realtime（producer 規約として読み替え） |
| Flutter/Android/iOS 公式一次情報 | 本 ADR 再整理時の調査で取得（詳細は PoC 計画書の証跡節） |

## 関連 ADR

- ADR-004: OS公式録音API優先（本提案が承認された場合に接続方式の範囲で改訂される。承認前は改訂されていない）
- ADR-005: PCM・sample clock・TimeMapのデータ契約（FFI 経由で転送されるデータの契約）
