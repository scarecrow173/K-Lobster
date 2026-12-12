# K-Lobster

## Core Policy

- **Executable Truth First**　型・コード構造 → 機械検証 → 診断 → 最小限の文章の順で考える。先の手段で表せたことを文書やスキルに重ねて書かない。
- **Everything as Validated Data**　素材、DataModel、イベントも検査対象にする。判定できる規約は [検査コード](scripts/validators/) と回帰テストにし、`mise run validate` に組み込む。
- **Diagnostics as Documentation**　違反箇所と直し方がその場で分かるよう、[共通の診断](scripts/validators/reporter.luau) を使う。
- **Phase-Gated Enforcement**　試作の自由度と、他のゲームも使う共有物の品質を両立する。[検査の適用範囲](scripts/validate.luau) はゲームの段階に合わせる。

## Stage-Gate Rules

作業前に対象ゲームの `phase.toml` を確認する。[移行条件](scripts/phases.luau) を満たしたかは人が判断する。検査を通すためにフェーズを変えない。

1. 試作で遊びの核を探る。本番素材の制作、Cloud 同期、共有パッケージの変更は禁止。
2. 代表的な画面や機能で設計と検査を実証する。承認前に量産しない。
3. 規約を満たしながら機能とコンテンツを揃える。検査は無効にしない。
4. 操作感と使いやすさを磨く。新機能や新規コンテンツは追加しない。
5. 重大な不具合と低リスクの修正に絞る。仕様変更、演出調整、リファクタリングは禁止。
6. 公開後の品質を守る。移行の承認を公開の許可とみなさない。

## Single Entrypoint

完了前に `mise run check` を実行する。失敗したら診断の対象と期待値を確認し、原因を直して再実行する。

## Where Non-Executable Context Lives

- 外部ツールの画面操作と開発の全体像は [README.md](README.md) に残す。
- 遊びの狙い、手触り、絵や音の方向性はゲームごとの [VISION.md](games/sandbox/VISION.md) に書く。
- 重要な設計判断の理由と見送った案は [docs/decisions/](docs/decisions/) に残す。
