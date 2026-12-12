# K-Lobster

## Core Policy

- **Executable Truth Only**　仕様の正本はコード、型、テストと制作物。文書やスキルに手順や規格を転記しない。
- **Everything as Validated Data**　新しい制約は [検査コード](scripts/validators/) と失敗を再現するテストにする。注意書きで済ませない。
- **Diagnostics as Documentation**　違反箇所と直し方を、その場で判断できる診断にする。
- **Phase-Gated Enforcement**　試作は短く回す。共有物は他のゲームにも影響するため、常に検査する。

## Stage-Gate Rules

作業前に対象ゲームの `phase.toml` を確認する。移行の判断は人に委ねる。検査を通すためにフェーズを変えない。

1. 試作で遊びの核を探る。本番素材の制作、Cloud 同期、共有パッケージの変更は禁止。
2. 代表例で設計と検査を実証する。承認前に量産しない。
3. 規約を満たしながら機能とコンテンツを揃える。検査は無効にしない。
4. 操作感と使いやすさを磨く。新機能や新規コンテンツは追加しない。
5. 重大な不具合と低リスクの修正に絞る。仕様変更、演出調整、リファクタリングは禁止。
6. 公開後の品質を守る。移行の承認を公開の許可とみなさない。

## Single Entrypoint

完了前に `mise run check` を実行する。失敗したら診断の対象と期待値を確認し、原因を直して再実行する。

## Where "Why" Lives

遊びの狙いは `games/<game>/VISION.md` に、後で判断を見直す理由や見送った案は `docs/decisions/` に短く残す。
