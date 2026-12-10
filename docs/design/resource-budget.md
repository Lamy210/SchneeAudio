# リソース予算（Android 4コア / RAM 3GB想定）

- 想定端末: 4コアCPU、RAM 3GBの低価格Android（および同等iOS）。
  本書の数値は**設計予算**であり、実機実測はNOT_RUN。
  ホスト計測（macOS）は参考値として明記する。
- 方針: 録音経路を最優先に保護し、MLはベストエフォートで落とす
  （埋め込み失敗時はUNKNOWNを返し、録音・時間軸を壊さない）。

## 予算配分（目標値）

| 資源 | 予算 | 根拠・現状 |
|---|---|---|
| 録音リング | 192KB（96,000 frames × 2B、モノラル16bit前提。ステレオでは倍） | PoCの実値。長時間でも固定 |
| ResourceGovernor予算 | ティア150MiB / ティア256MiB（coreに実装済み） | `ResourceBudget.tier150/tier256`。録音は常時許可、推論はpressure連動で縮退 |
| Dartヒープ（SDK常駐分） | ≤64MB目標 | 有界キュー・イベント保持（既定1,024件）等で上限を契約化。実測はNOT_RUN |
| VADモデル（Silero） | 約2MB級の重み | PoCで使用中。製品同梱可否はライセンスゲート（表記矛盾あり、未解決） |
| 話者埋め込みモデル | ≤28MB（ヘッド除去版27.4MB） | 分類ヘッド除去で-32%。量子化はFAILのためfp32が前提 |
| 推論スレッド | intra-op ≤2を目標 | **未実装**（現行PoCはORT既定）。`schnee_audio_ml` 設計時にOrtSessionOptionsで上限を設定する |
| 埋め込み並列 | 1 isolate（直列） | worker isolate設計はplanned。UIスレッドを塞がないこと |
| 合計SDK RSS目標 | ≤256MB | モデル＋活性＋Dartヒープの見積もり。実機検証はNOT_RUN |

## 動作条件と劣化順序

1. メモリ逼迫時: 埋め込みをスキップしUNKNOWNにする（録音継続）。
2. キュー飽和時: 録音優先。解析側の欠落はgapイベントで明示（既存契約）。
3. 熱・CPU逼迫時: VADは継続、埋め込み間隔を落とす（将来のml層で実装）。
4. モデルロード失敗時は例外で落とさず、機能無効＋構造化エラー通知。

## ホスト参考値（端末性能の証拠ではない）

- E2Eハーネス（Dart VM＋ORT＋両モデル常駐）の最大RSS: 旧世代ハーネスで
  約430–575MB（`/usr/bin/time -l`、v6では未採取）。
  これはVMと計測基盤込みの値であり、製品SDKの予算充足を示さない。
- ホストRTF: v6世代0.016–0.108（全104モード記録）、v8世代（expand/SCD追加後）
  0.017–0.209（全80モード記録）。いずれも単回計測・ウォームアップ混在の参考値。
- Governorの縮退定義: 90%使用でauto-degraded（上限75%への崖あり）、
  degradedではスロット半減（下限1）とbackground拒否、critical遷移で
  推論リースを自動revoke（会計返却は保持者のrelease時）。
  4コア端末での推論時間は NOT_RUN。

## 実装済み（core）

- `ResourceGovernor`: 予算ティア、スロット/バイト上限、pressure
  （normal/degraded/critical＋90%自動縮退）、cancelAllInferences。
  ML層は lease を取得し、revoke時はUNKNOWNへ縮退する契約。

## 未実装の制御（TODOとして明記）

- ORTセッションスレッド数はPoCランタイムに実装済み（intra/inter設定、ホストで動作確認）。製品ML層での予算連動（Governor→セッション生成）は未接続
- モデルファイルサイズ/ダイジェストのロード時検証（契約はあるが製品層は未作成）
- 低メモリ通知（Android onTrimMemory / iOS memory warning）への応答
- 量子化（静的INT8の較正検証は `UNKNOWN`。動的量子化はFAIL済み）
- Worker IsolateパターンはPoCで実証済み（lease事前確認＋区間間キャンセル、直接計算とcos=1.0）。製品ml層への組込みはplanned
