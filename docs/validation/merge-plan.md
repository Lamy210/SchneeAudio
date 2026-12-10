# PR #1 マージ条件と分割計画

- 版: 2026-12-10
- 対象: PR #1（ブランチ `docs/technical-proposal-v0.1`、base `main`）
- 原則: **マージは行わない**（本書は条件と計画の定義のみ。人間の承認が前提）

## マージ条件（全て満たすこと）

1. CI がグリーン（`dart.yml` の openspec-check/core/dsp/ml/flutter-pkg、および必要に応じて native-poc）。
2. 独立レビュー指摘の解消または残存指摘の明示的受諾（記録に残す）。
3. 製品パッケージに未承認PoC依存が混入していないこと（`poc/` は製品依存グラフ外であること。SBOMとpubspecで確認）。
4. ADR-009（接続方式）・ADR-010（リサンプラー正式採用ゲート）の扱いがマージ時点の状態と一致していること（proposed のままマージする場合は、その旨をPR本文に明記し「承認済み」扱いをしない）。
5. 人間のマージ承認。

## PR分割計画（推奨）

現PRは提案書・運用基盤・製品実装・隔離PoCを含むため、マージ前に次の順序で分割することを推奨する:

| 順 | 内容 | 含めるもの | 依存（先行必須） | 除外するもの |
|---|---|---|---|---|
| 1 | 提案書・設計・ADR・OpenSpec・運用基盤 | `docs/`, `openspec/`, `CLAUDE.md`, `.claude/`, `tool/`（`check_openspec.dart` のみCI対象。`generate_sbom.dart`/`cve_osv_scan.py` は同梱のみでPR1では実行対象外）、`.gitignore`、`README.md`、`.github/workflows/dart.yml` の openspec-check ジョブのみ | なし（単独でCI通過可能: openspec-checkのみ有効化したワークフローで同梱する。`.github/` 全体をPR1に含めると他ジョブが存在しない作業ディレクトリを参照し失敗するため、ワークフローは成果物ごとに分割する） | `packages/`, `poc/` への参照ジョブ |
| 2 | Core（契約＋Pipeline＋Recordingモデル） | `packages/schnee_audio_core`、dart.ymlのcoreジョブ | 1（契約ドキュメント） | `poc/`、dspジョブ |
| 3 | DSP | `packages/schnee_audio_dsp`、dart.ymlのdspジョブ | 2（coreへのpath依存） | `poc/` |
| 3.5 | ML契約パッケージ | `packages/schnee_audio_ml`、dart.ymlのmlジョブ | 2（coreへのpath依存。現行コードのdsp依存なし） | 推論実装・モデルファイル（ゲート未達） |
| 3.6 | Flutter契約パッケージ | `packages/schnee_audio_flutter`、dart.ymlのflutter-pkgジョブ | 2（coreへのpath依存）、PR3.5確定後（dart.yml編集の直列化） | ネイティブ実装（ADR-009ゲート未達） |
| 4 | Flutter録音PoC | `poc/flutter_recording_poc`、native-poc.ymlの ring-sanitizers / flutter-poc-host / flutter-poc-ios-simulator ジョブ | なし（製品パッケージに依存しない自己完結。Dart契約モデルはコピーではなく参照のみ） | `packages/` への依存追加 |
| 5 | ORT/Silero/TitaNet PoC | `poc/ort_silero_poc`、native-poc.ymlの ort-poc-host ジョブ（pub get + format + analyze + test）、`poc/e2e_real/`（スクリプトのみ）、`poc/resampler_benchmark`、`poc/opus_flac_poc`、`poc/rnnoise_poc`（単独Python/資料、CI対象外） | 2, 3（harnessがcore/dspをpath依存）、4確定後（native-poc.ymlへのジョブ追加の競合回避） | モデルバイナリ（リポジトリに含めない。/tmp取得手順のみ） |

各PRは単独でCIが通過する構成とする（製品PRは `dart.yml`、PoC PRは `native-poc.yml`）。ワークフロー自体も各PRで「そのPRで存在する成果物だけを参照する」形に分割・段階追加する（PR1: openspec-checkのみ → PR2: +core → PR3: +dsp → PR4: native-poc導入 → PR5: ortジョブ追加）。4と5の順序入れ替えは、ワークフロー競合の調整を前提に限る。

分割の実行手順（マージ承認時）:

1. ブランチを段階別に再構成する（下記「分割ブランチ準備手順」のパス累積方式）。
2. 製品系PRでは `poc/` を含めない。PoCは別PRとして残し、製品マージのブロッカーにしない。
3. 分割後、各PRでCI（dart.yml / native-poc.yml）を再実行し、OpenSpec整合性チェッカーを通す。

## 未承認PoCの混入防止チェック（マージ前確認）

- `packages/*/pubspec.yaml` の dependencies が承認済み範囲のみ（現状: core=Dart SDKのみ、dsp=core pathのみ、ml=core pathのみ、flutter=core path + flutter sdkのみ。いずれもPoC依存なし）。
- `poc/` から `packages/` への依存はあるが逆方向はないこと（製品コードがPoCをimportしていないこと。grepで確認）。
- モデル重み・実音声fixtureがリポジトリに含まれていないこと（`.gitignore` の `models/`、生成fixture除外が有効なこと）。

## 分割ブランチ準備手順（2026-12-10追記）

現PR（78コミット超、論理単位で項目別にコミット済み）を次の手順で分割する
（実行はマージ承認時。本ラウンドでは手順の確定と検証のみで、ブランチは未作成）:

1. コミットを古い順に列挙し、対象パスだけを累積する
   （`git checkout <commit> -- <paths>` をコミット順に適用し、
   削除・リネームは各コミットで処理する）。
   コミット単位の cherry-pick では他領域が混入するため不可
   （2026-12-10の分割シミュレーションでPR1–PR3のPASSを確認済み）。
   `.gitignore` と `README.md` はPR1の範囲に含める。
   `tool/` はPR1に同梱するが、CI対象は `check_openspec.dart` のみ。
   `generate_sbom.dart`（core+dspのlock必須）と `cve_osv_scan.py` は
   PR1では同梱のみで実行対象外（実行可能になるのはPR3以降）。
   - PR1（docs/基盤）: `docs/ openspec/ tool/ .claude/ CLAUDE.md .gitignore README.md` ＋
     `.github/workflows/dart.yml` の openspec-check ジョブのみ
   - PR2（core）: `packages/schnee_audio_core` ＋ dart.yml coreジョブ
   - PR3（dsp）: `packages/schnee_audio_dsp` ＋ dart.yml dspジョブ
   - PR3.5（ML契約）: `packages/schnee_audio_ml` ＋ dart.yml mlジョブ
   - PR3.6（Flutter契約）: `packages/schnee_audio_flutter` ＋ dart.yml flutter-pkgジョブ
   - PR4（録音PoC）: `poc/flutter_recording_poc` ＋ native-poc.yml
   - PR5（ML PoC）: `poc/ort_silero_poc poc/e2e_real poc/resampler_benchmark poc/opus_flac_poc poc/rnnoise_poc` ＋ ortジョブ
2. 各段階で検証する: `dart tool/check_openspec.dart`（PR1以降）、
   対象パッケージの `dart analyze && dart test`（PR2/PR3/PR3.5、
   PR3.6はflutter版の analyze/test）、
   PoCのanalyze/testとring sanitizer、exampleのanalyze/test（PR4）、
   ort PoCのanalyze/testとPythonのpy_compile（PR5）。
   出典SHA `5b157ee` のツリーでは全てPASSを確認済み（2026-12-11の最終シミュレーション。ただし下記の限定付き。その後のコミットは実分割時に再検証する）。再検証（出典 `2a0b8b7`、2026-12-11）では PR3.6 にテスト不整合1件（タイムアウト意味論の矛盾）を検出し修正済みであり、実分割時は最新SHAで再累積・再検証すること。
ただし検証範囲は段階ごとに限定される: PR4の iOS シミュレータ
ジョブはワークフロー検証のみでローカル未実行（NOT_RUN。
macOS CIでのみ検証される前提）であり、PR5のPython群の実行は
NOT_RUN（py_compileとホストでの手動再現のみ）。
実分割時は出典コミットを1つのSHAに固定してから再累積し
（メイン側の未コミット変更は含めない）、各段階でCIを再実行すること。
PR2はその時点のtipから再累積する（シミュレーション後にcore修正が
入ると旧PR2から脱落するため。2026-12-11の最終シミュレーションは
出典 `ae7b043` で全段階PASSを確認済み（`2a0b8b7` 時点では PR3.6 にテスト不整合1件があり修正済み）。その後の修正コミットがある
場合は実分割時に再検証すること）。
PR4のiOSビルドはmacOS CIでのみ検証される前提を明記する。
PR5のPython群（e2e_real、resampler_benchmark、opus_flac_poc、ort tool配下の3件を含む計9ファイル）は手順とスクリプトが
リポジトリに同梱されているが、バージョン固定済み環境（requirements）と
外部データ（LibriSpeech tarball・モデル・生成フィクスチャ）が無く
CIでの再現はしない。「手動再現のみ・CI対象外」とPR本文に明記すること
（dart側の analyze/test はCI対象）。
3. ワークフローは段階ごとに「その段階で存在する成果物だけを参照する」
   形に分割する（現行の dart.yml/native-poc.yml は最終形であり、
   そのままPR1へ入れると存在しないディレクトリを参照して失敗する
   ことを分割シミュレーションで実測済み）。
   具体的には最終形からジョブを抽出・段階追加する:
   PR1=openspec-checkのみ → PR2=+core → PR3=+dsp → PR3.5=+ml → PR3.6=+flutter-pkg。
   dart.yml は全PRが編集するため、PR1→PR2→PR3→PR3.5→PR3.6 は直列マージを前提とする。
4. ADR整合性: ADR-009/ADR-010 はproposedのまま分割してもよく、
   その場合は各PR本文に「承認済み扱いをしない」旨を明記する。

