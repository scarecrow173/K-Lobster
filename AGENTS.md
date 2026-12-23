# K-Lobster

## Core Policy

- **Executable Truth First**　型・コード構造、機械検証、診断の順に検討する。文書やスキルには、そこから読み取れない判断の背景や手動操作を残す。
- **Everything as Validated Data**　素材、DataModel、イベントも検査対象にする。判定できる規約は [検査コード](scripts/validators/) と回帰テストにし、`mise run validate` に組み込む。
- **Diagnostics as Documentation**　違反箇所と直し方がその場で分かるよう、[共通の診断](scripts/validators/reporter.luau) を使う。
- **Phase-Gated Enforcement**　試作の自由度と、他のゲームも使う共有物の品質を両立する。[検査の適用範囲](scripts/validate.luau) はゲームの段階に合わせる。

## Stage-Gate Rules

作業前に対象ゲームの `phase.toml` と [ライフサイクル](docs/lifecycle.md) の該当箇所を読む。共有部分を変えるときは影響を受ける各ゲームを確認する。依頼が現在の制約に触れる場合は、着手前に範囲を確認する。

移行の審査には [phase-gate](.apm/skills/phase-gate/SKILL.md)、素材の制作と同期には [asset-pipeline](.apm/skills/asset-pipeline/SKILL.md) を使う。検査を通すためにフェーズを変えない。移行と公開はそれぞれ人の判断を仰ぐ。

## Single Entrypoint

完了前に `mise run check` を実行する。失敗したら診断の対象と期待値を確認し、原因を直して再実行する。

- 新しいゲームは手動でディレクトリを作らず、`mise run game:new <name>` で作成する。
- Studio の起動・MCP 接続、実機テスト、画面確認、撮影の前に [studio-connect](.apm/skills/studio-connect/SKILL.md) を使う。
- AgentBridge と複数 Worker で遊び方を評価するときは [agentic-playtest](.apm/skills/agentic-playtest/SKILL.md) を使う。

## Shared Production Foundations

- アニメーション生成は Studio MCP の `generate_animation`、モーションは Wally の `FractalitySpring`、BGM は `audio-studio-mcp` を使う。
- 最新の Luau / Wally / Blink の仕様は Context7 MCP で確認する。
- 通信は `games/<game>/network/*.blink` を編集し、`mise run net:gen` で生成する。
- 宣言的パーティクルは `packages/vfx-kit` を使う。
- プレイヤー入力には `packages/action-bus` を使う。
- Studio MCP のプレイテストでは、クライアントで `packages/agent-bridge` の `observe()` と `dispatch()` を `game.ReplicatedStorage.__K_LOBSTER_AGENT:Invoke(...)` から呼び、`screen_capture` で画面も確認する。
- 動画撮影と録画検査は [movie-capture](.apm/skills/movie-capture/SKILL.md) を使う。

## Where Non-Executable Context Lives

- 外部ツールの画面操作は [README.md](README.md)、段階ごとの判断は [ライフサイクル](docs/lifecycle.md) に残す。
- 遊びの狙い、手触り、絵や音の方向性はゲームごとの `games/<game>/VISION.md` に書く。
- 重要な設計判断の理由と見送った案は、全体に関わるものを [docs/decisions/](docs/decisions/)、ゲーム固有のものを `docs/games/<game>/decisions/` に残す。資料の配置は[ドキュメント一覧](docs/README.md)を参照。
