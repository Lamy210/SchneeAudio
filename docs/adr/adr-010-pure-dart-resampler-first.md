# ADR-010: リサンプラーは Pure Dart Polyphase FIR を第一候補とし、SpeexDSP は比較ベンチマーク対象に限定する

- **ID:** ADR-010
- **Status:** proposed（方針方向は人間指示 2026-12-10。正式採用は本ADRのゲート証跡で確定）
- **日付:** 2026-12-10 JST
- **決裁者:** 人間（方向指示）／正式採用はゲート証跡後の承認

## Context

- SpeexDSP は最終リリース（1.2.1）が 2022 年であり、マージ権限は tmatth に 47:1 で集中し、リリース権限の分散を確認できない（UNKNOWN）。長期未リリースと権限集中のため、製品依存候補として維持する合理性が低下した。
- Pure Dart の windowed-sinc（polyphase ファミリー、ストリーミング・係数キャッシュ・flush 付き）は、ホスト検証で周波数応答・出力数規則・遅延を厳密に制御できることを実測で示した（`docs/investigation/resampler-adoption-2026-12-10.md`）。
- 6 比（16/24/44.1/48kHz 相互変換）への対応は有理数比の厳密計算で可能であり、TimeMap の floor 規則と遅延の織り込みが最も単純である。

## Decision

1. **SpeexDSP を正式な製品依存候補から除外する。** 比較ベンチマークの対象としてのみ扱い、製品コードへの FFI 依存を前提としない。
2. **Pure Dart Polyphase FIR を第一採用候補とする。** 正式採用は下記ゲートを満たした時点とする（本 ADR は候補指定であり、性能未検証のままの正式採用宣言ではない）。
3. Pure Dart で性能要件（実機 RTF / メモリ）を満たせない場合に限り、成熟したネイティブ OSS または最小限のネイティブ高速化を再検討する（その際も ADR-003 ハードゲートを維持する）。

## 正式採用ゲート（全て満たすこと）

| # | 項目 | 基準 | 現状 |
|---|---|---|---|
| G1 | 通過域 | 出力ナイキストの 0.9 倍以下の周波数で振幅 ≥ 0.98（±0.17dB） | PASS（ホスト実測。例: 48k→16k で 7.5kHz 0.989） |
| G2 | 阻止域 | 出力ナイキストの 1.125 倍以上の入力に対する折り返し成分 ≤ -50dB | PASS（ホスト実測。例: 9kHzで -75dB、ZC=32既定） |
| G3 | 出力数規則 | flush後の総出力数 = `floor(N*out/in)`（全P0比・奇数長含む） | PASS（テストで固定） |
| G4 | 遅延 | タイムスタンプ位置ずれ0（zero-phase中心核）、バッファリング遅延は `latencyInputSamples` として公開 | PASS（インパルス位置で検証） |
| G5 | 実機性能 | NFR-03暫定基準（基本DSP RTF ≤ 0.1）を実機AOTで測定 | **NOT_RUN**（ホストAOTコンパイル・実行はPASSするが実機計測が未実施） |
| G6 | メモリ | ストリーミング時の保持バッファ有界（history compaction） | PASS（ホスト実測。実装は単調増加しない） |

G5 が未達の間は「第一候補（proposed）」のままとし、正式採用・リリースGOとはみなさない。

## Consequences

- 良い影響: FFI/NDK/Xcode ビルドパイプラインがリサンプラーのために不要になる。floor 規則・遅延・出力数を厳密に制御でき、TimeMap との整合が単純になる。ライセンス・供給網リスクはゼロ（自組織コード）。
- 悪い影響: 演算は Dart ループ（明示的 SIMD なし）。実機 RTF は未検証であり、基準を満たさない場合は再検討が必要。カーネル設計（ZeroCrossing数）の選定が品質と速度のトレードオフになる（既定32で -75dB@1.125×Nyquist を実測）。
- SpeexDSP は比較ベンチマーク対象としてのみ残すため、その解析コードやバイナリを製品に同梱しない。

## Alternatives

1. SpeexDSP FFI（従来の第一候補）→ 却下（本ADR）。ベンチマーク対象としてのみ維持。
2. libsoxr → 却下（2018年最終コミットで実質停止、LGPLの扱いも法的判断事項）。
3. WebRTC PushSincResampler → 抽出コスト大（GN/Bazel、Bazel経路の10msブロック固定・繰り越し規則の設計が必要）。比較ベンチマークの参照仕様としてのみ使用。
4. OS公式API（iOS AVAudioConverter）→ Androidに対応物がなく品質・遅延が不透明なため不可。

## 根拠文書

- `docs/investigation/resampler-adoption-2026-12-10.md`（実測スイープ・SciPy比較・AOT・メモリ）
- `docs/investigation/resampler-comparison-2026-12-10.md`（候補比較）
- `docs/investigation/speex-upstream-2026-12-10.md`（SpeexDSP体制の一次調査）
- `docs/design/dsp-pipeline.md` §1（改訂後の設計）

## 関連 ADR

- ADR-003: OSSハードゲート（本ADRによりSpeexDSPは候補から除外される）
- ADR-005: データ契約（floor規則・遅延の解釈の正本）
