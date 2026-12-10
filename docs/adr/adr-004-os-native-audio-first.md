# ADR-004: OS公式録音API優先、低遅延時のみOboe等

- **ID:** ADR-004
- **タイトル:** OS公式録音API優先と低遅延要件確認後のOboe採用
- **Status:** proposed
- **日付:** 2026-12-10
- **決裁者:** 人間・未承認
- **根拠文書:**
  - `docs/technical-proposal-v0.1.md` Section 4, 10
  - `docs/investigation/oss-audit-dsp-system.md` Section 4
  - `CLAUDE.md` 機能スコープ
  - `docs/design/core-contracts.md` (v0.2-draft)

## Context

Android/iOS の音声入出力には複数の選択肢がある:
- OS公式API（Android AudioRecord/AudioTrack, iOS AVAudioEngine/AVAudioSession）
- クロスプラットフォームOSS（Oboe, miniaudio）
- Flutterラッパー（record, coast_audio）

低遅延・高品質な音声I/Oは重要だが、不要な依存を増やすことは供給網リスクと保守コストを増大させる。P0では「録音・PCM変換・VAD」が必須であり、双方向低遅延通信は対象外である。

## Decision

1. **P0はOS公式APIを使用する（提案）:** Android は AudioRecord/AudioTrack、iOS は AVAudioEngine/AVAudioSession を Native shim 内で利用する。Dart と Native shim の接続方式は **ADR-009（proposed）で提案中**であり、人間承認までは確定しない。承認された場合、ADR-004 はその範囲で改訂される。
2. **Oboe はP1候補とする:** 低遅延再生・双方向通信の要件が確認された時点で採用を検討する。現時点では低遅延要件の実機測定は NOT_RUN であり、必要性は未検証。
3. **miniaudio は不採用:** ハードゲート「実働メンテナー>=2」FAIL（bus factor 1）。ABI安定性も保証されていない。
4. **小規模Flutterラッパーは不採用:** record, coast_audio 等は規模基準未達かつ公開APIに第三者型を露出させる設計原則に反する。
5. **バックグラウンド録音・割り込み対応は必須:** Android Foreground Service、iOS AVAudioSession interruption handling を実装する。責務分界: FGS の Service 実体・manifest 宣言と iOS の Info.plist・権限宣言はアプリ責務、SDK は shim と構造化エラーを提供する（詳細は ADR-009 責務分界表）。

## Consequences

**良い影響:**
- 追加依存なしでP0機能を満たせる
- OS更新への追従が公式ドキュメントベースで可能
- 低遅延が必要ないアプリに不要なNativeバイナリが混入しない

**悪い影響:**
- Android/iOS の Native レイヤ（Kotlin/C++/Swift ラッパー）実装が二重になる（接続方式は ADR-009 承認時に確定）
- 低遅延パスの最適化はOS APIの範囲内に限定される
- Oboe採用時の移行は Native レイヤの差し替えに限定される可能性がある（接続方式は ADR-009 承認時に確定）

**制約:**
- 実機での遅延測定・比較テストはPoCフェーズで実施予定（現在はNOT_RUN）
- Android 32bit対応は未確定

## Alternatives

1. **最初からOboe採用:** 低遅延不要なら過剰依存のため不採用
2. **miniaudio採用:** ハードゲートFAILのため不採用
3. **recordパッケージ使用:** 規模基準未達・API露出のため不採用

## 証跡

- `docs/technical-proposal-v0.1.md` Section 4: OS公式API優先の方針
- `docs/investigation/oss-audit-dsp-system.md` Section 4: Oboe vs OS公式API比較表
- `docs/investigation/oss-audit-dsp-system.md` Section 2.8: miniaudio REJECT判定
- `docs/technical-proposal-v0.1.md` Section 10: PoCゲートに実機ビルド・遅延測定を含む
