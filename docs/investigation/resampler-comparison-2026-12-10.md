# リサンプラー候補 比較評価（2026-12-10）

- 方法: 公式リポジトリ/API・公式ドキュメントの直接取得。ARM64 実ビルドは全候補 **NOT_RUN**。
- 位置づけ: 比較評価であり採用承認ではない。Pur Dart PoC の実測値（ホスト）は本書§4に明記し、実機性能の証跡にはしない。

## 比較表

| 候補 | ライセンス | メンテナンス（直近12ヶ月・下限） | 音質・遅延 | ARM64 | 適合所見 |
|---|---|---|---|---|---|
| SpeexDSP（GitLab正本） | BSD-3-Clause（COPYING本文確認） | commit 131件/下限6名。マージ47:1集中、リリース作成者は tmatth のみ。権限分散は UNKNOWN | windowed sinc（Kaiser）、quality 0〜10。遅延は `get_*_latency()` で取得可 | meson/autotools で NEON 有効、**CMake では NEON 無効**。実ビルド NOT_RUN | 技術適合は最有力だがゲート UNKNOWN のため正式採用不可 |
| libsoxr | LGPL-2.1-or-later（同梱 pffft は別） | **0コミット**（最終 2018-02-24）。実質停止 | FFT過サンプル＋bandlimited補間。`soxr_delay()` で遅延取得可（HQで約20msと大） | CMake単一。aarch64 probe の成否 UNKNOWN | vendoring＝自前保守。LGPL静的リンクの義務は法的判断事項。BLOCKED寄り |
| WebRTC PushSincResampler | BSD-3-Clause（+PATENTS） | プロジェクト自体は活発だが resampler 固有変更は窓内0件。submitter は LUCI ボット集中 | Blackman窓32タップ固定、10msブロック制約。遅延は小さい（約0.33ms@48k） | NEON存在するが GN/Bazel ツリーからの抽出コスト大 | 任意長 AudioFrame にはバッファ層必須。抽出範囲の確定が先行課題 |
| OS API | 非OSS | OSベンダー管理 | Android に変換APIなし（`setPlaybackRate` は再生速度変更）。iOS `AVAudioConverter` は品質・遅延・サンプル数が不透明 | 不要 | 単独採用不可（片プラットフォームのみ・不透明） |
| Pure Dart Polyphase FIR | 自組織（依存なし） | 自組織 | windowed sinc原型をpolyphase化する設計。遅延=(原型長-1)/2 と厳密に定義可能 | Dart AOT（FFI不要）。SIMDなし、スループットは UNKNOWN | floor規則とTimeMap遅延を最も厳密に制御可能。工数の中心は検証テスト |

## SchneeAudio 要件への適合

- 6比（16/24/48k相互）: Speex/libsoxr は可。WebRTC は10msブロックで全比整数になるため可（バッファ層前提）。OSは不可（Android）/片側のみ（iOS）。Pure Dart は整数位相で厳密に実装可。
- floor規則: Pure Dart は構成上厳密。FFI候補は flush 時の総出力数が floor と一致するか **NOT_RUN**（要P3実測）。
- TimeMap遅延: Speexは整数APIで織込可。libsoxr は double の round が必要。WebRTC/iOS は実測確定が必要。Pure Dart は設計値厳密。

## PoC で実測すべき項目（共通fixtures）

P1 アンチエイリアス抑圧量（目標 -60dB、§6の暫定目標との差分）／ P2 遅延実測（インパルス位置 vs API報告値）／ P3 floor整合（N=1〜1000、単発・分割・flush後総数）／ P4 RTF（実機、NFR-03暫定 ≤0.1）／ P5 チャンク境界連続性／ P6 ARM64実ビルド／ P7 priming・初回出力。現状はいずれも **NOT_RUN**（Pure Dart PoC のホスト測定を除く）。

## Pure Dart PoC 実測（ホスト、2026-12-10）

実装: `packages/schnee_audio_dsp/lib/src/polyphase_resampler.dart`（offline windowed-sinc、Blackman窓、zero-phase。ストリーミングではない実験用）。

| 項目 | 方法 | 実測（ホストJIT） |
|---|---|---|
| アンチエイリアス | 20kHz正弦（48kHz入力、振幅1.0）を16kHzへ変換し、4kHz折り返し成分をDFT計測 | 振幅 約0.000001（約 -117dB）※窓中央部のみ。テストでは <0.02 を合格条件として固定 |
| 通過域保存 | 440Hz振幅0.8（48k→16k） | 0.79999（目標0.8、誤差 2e-5未満） |
| 遅延 | インパルス位置1000（48k）→16k出力ピーク | index 333 = round(1000/3)。zero-phase設計どおり |
| 出力数 | 各比 | `floor(N*out/in)` と一致（テストで固定） |
| 処理時間（参考） | 3秒48k→16k の単発コールド実行 | 132ms（ホストJIT、初回コンパイル含む）。**実機RTFの証跡ではない（NOT_RUN）** |

演算量の見積もり根拠（Kaiser設計式、A=60dB仮定）: 原型長 109〜217、polyphase時タップ/出力 約72、約1.2〜3.5M MAC/s/ch。Dartループの実スループットは UNKNOWN であり、RTF ≤0.1 の可否は実機PoCが必須。

## 証跡

- SpeexDSP（GitLab正本）: https://gitlab.xiph.org/api/v4/projects/22 （詳細は `speex-upstream-2026-12-10.md`）
- libsoxr: https://api.github.com/repos/chirlu/soxr/commits , https://raw.githubusercontent.com/chirlu/soxr/master/LICENCE
- WebRTC: https://webrtc.googlesource.com/src/+/main/common_audio/resampler/push_sinc_resampler.h?format=TEXT
- Android: https://developer.android.com/reference/android/media/AudioTrack#setSampleRate(int)（`setPlaybackRate` の定義）
- iOS: https://developer.apple.com/documentation/avfaudio/avaudioconverter
