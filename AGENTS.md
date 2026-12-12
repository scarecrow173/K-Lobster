# K-Lobster 開発ガイド

## 最優先ルール

作業前に必ず対象ゲームの `games/<game>/phase.toml` と [開発フェーズ](docs/lifecycle.md) を読み、現在の禁止事項を守る。共有部分を変更する場合は影響を受ける全ゲームを確認する。宣言がない場合や依頼が制約に反する場合は、実装に入る前に対象と進め方を確認する。

Phase 1 では本番素材の制作、Cloud 同期、`packages/` の変更を禁止する。Phase 4 では新機能と新規コンテンツ、Phase 5 ではリファクタリングや演出・仕様の変更を禁止する。移行には `phase-gate` を使う。検査を通すためにフェーズを変更しない。

## ディレクトリと責務

- `games/<game>/src/{client,server,shared}/` にゲームのコードを置く。Rojo 管理下のスクリプトはファイル側で編集する。
- `packages/<package>/` に共有ライブラリを置く。Sandbox の `CoreUtils` は共通の Rojo プロジェクトをマウントする。内部ライブラリの Wally 公開は不要。
- `assets/{ui,audio,meshes}/` にゲームで使う共有原盤を置く。ゲーム固有の原盤は `games/<game>/assets/` に置き、配信する素材はルート `asphalt.toml` の入力に登録する。
- `assets/branding/` はリポジトリのロゴ置き場。README などの文書から直接参照し、Asphalt の同期対象から外す。
- `.apm/skills/` はプロジェクトが管理するスキル。外部スキルは `apm.yml` で選び、`apm.lock.yaml` で固定する。`.agents/skills/` は展開先。

## Luau とテスト

- 手書きの `.luau` は `--!strict` で始める。モジュールの公開関数には引数と戻り値の型を書く。
- Roblox サービスに依存する処理はゲーム側に置く。純粋ロジックは Lune で読み込めるモジュールにする。
- `*.spec.luau` は `function(test)` を返し、`test("説明", function() ... end)` でテストを登録する。失敗時に状況が分かる assertion メッセージを書く。ゲーム内には spec をマウントしない。
- Roblox の描画、入力、ネットワーク、アセット再生は Studio のプレイテストで確認する。

## アセットと文章

- `asset-pipeline` の手順に従う。UI アイコンは原則 `currentColor` の SVG で作成し、Asphalt で PNG に変換して同期する。表示色は `ImageColor3` で指定する。
- 効果音は `lumina-sfx` で制作し、共有 WAV は `assets/audio/` に置く。使用する音量で試聴する。
- ユーザー向けテキストと README は `humanizer` の観点で推敲する。重複を省き、プレイヤーや作業者に必要な情報を残す。
- Asphalt の生成モジュールは直接編集しない。公開用の `asphalt.lock.toml` は Git に含める。

## mise タスク

| タスク | 操作 |
| --- | --- |
| `setup` | CLI のバージョン確認と Wally・APM の依存関係の導入 |
| `assets:debug` | PNG 変換と Luau 参照生成を隔離ディレクトリで検証 |
| `assets:studio` / `assets:cloud` | Studio ローカル / Open Cloud にアセットを同期 |
| `format` / `format:check` | Luau の整形 / 整形チェック |
| `lint` | Selene で静的解析 |
| `test` | Lune の単体テストとフェーズ検査の回帰テストを実行 |
| `validate` | 各ゲームのフェーズ宣言と、その段階で必要なソース・テスト・素材を検査 |
| `build` | 各ゲームの `build/<game>.rbxl` を生成 |
| `serve` / `sourcemap` | Rojo 同期サーバーを起動 / エディタ用の対応表を生成 |
| `check` | 整形チェック、lint、validate、テスト、ビルドをまとめて実行 |

作業を完了する前に `mise run check` を実行する。
