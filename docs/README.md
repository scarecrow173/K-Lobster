# K-Lobster ドキュメント

| 目的 | 入口 |
|---|---|
| ゲームの企画や検証を読む | [ゲーム一覧](games/README.md) · [Tandem Rails のコンセプト比較](games/tandem-rails/design/concepts/README.md) |
| 複数のゲームで使う仕組みを調べる | [共通開発基盤](platform/README.md) |
| 開発段階と審査の進め方を確認する | [開発ライフサイクル](lifecycle.md) |
| プロジェクト全体の判断の背景を知る | [段階を分ける理由](decisions/stage-gates.md) |

## 資料を追加するとき

ゲーム固有の調査、企画、技術設計、試遊記録は `docs/games/<game>/`、ゲームをまたいで再利用する仕組みは `docs/platform/` に置く。判断の経緯は、全体に影響するものを `docs/decisions/`、ゲーム固有のものを `docs/games/<game>/decisions/` に残す。

ゲームの狙いと開発段階はゲーム直下の `VISION.md` と `phase.toml` を参照する。操作手順は現在の動作に合わせて更新し、測定結果には当時の条件を残す。

[リポジトリの入口と環境構築](../README.md) · [開発方針](../AGENTS.md)
