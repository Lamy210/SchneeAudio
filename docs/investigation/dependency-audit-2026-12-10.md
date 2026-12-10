# 依存関係監査（2026-12-10）

- 対象: `packages/schnee_audio_core`, `packages/schnee_audio_dsp` の `pubspec.yaml` / `pubspec.lock`
- 方法: pubspec と解決済みロックファイルの直接確認、pub キャッシュ内 LICENSE の冒頭確認、`lib/` 内のネットワークAPI使用検索

## 実行時依存

| パッケージ | 依存 | 備考 |
|---|---|---|
| `schnee_audio_core` | なし（Dart SDK のみ） | 契約どおり |
| `schnee_audio_dsp` | `schnee_audio_core`（path, 0.1.0） | リポジトリ内パッケージのみ |

## 開発時依存（dev_dependencies、いずれも Dart プロジェクト公式）

| パッケージ | 解決版 (lock) | ライセンス | 証跡 |
|---|---|---|---|
| lints | 5.1.1 | BSD 系（Dart project LICENSE） | pub キャッシュ `lints-5.1.1/LICENSE` で再配布条項を確認 |
| test | 1.34.0 | BSD 系（Dart project LICENSE） | pub キャッシュ `test-1.34.0/LICENSE` で再配布条項を確認 |
| （推移）matcher | 0.12.20 | BSD 系（test 同梱） | lock の解決記録のみ。個別LICENSE未確認 |
| （推移）path | 1.9.1 | BSD 系（Dart project） | lock の解決記録のみ。個別LICENSE未確認 |

## 確認結果

- `lib/` 内に `dart:io` / `package:http` / `Socket` / `HttpClient` の使用は **0件**（grep 確認）。SDK からの外部通信なし。
- 未承認の第三者 OSS・モデルの新規追加なし。SpeexDSP 等の FFI 依存は未導入（ゲート未達のため）。
- SBOM 相当: 両パッケージの `pubspec.lock` を証跡として保持する。

## 未確認事項

- 推移依存（matcher/path）の個別 LICENSE 本文: **NOT_RUN**（lock 記録と公式パッケージであることに基づく暫定扱い。本番配布前に再確認する）。
- 既知脆弱性（CVE）スキャン: **NOT_RUN**（監査ツール未実行）。
- `dart pub outdated` 等の鮮度確認: **NOT_RUN**。
