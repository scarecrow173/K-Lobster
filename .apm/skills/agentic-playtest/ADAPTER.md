# ゲーム別アダプターの作り方

## 最初の動作確認

1. 対象ゲームの `phase.toml` と `docs/lifecycle.md` を確認する。新規ゲームの作成は `mise run game:new` を使う。
2. 既存ゲームに `playtest/` がなければ `mise run playtest -- init <game>` を実行する。既存ディレクトリは上書きしない。既存アダプターには以下の定義だけを追加する。
3. ローカル推論を起動し、`mise run playtest -- flow <game> example-01 --flow choice` を実行する。ひな形は図形を2回選ぶ1人用の動作確認用ゲーム。実際のゲームの評価には含めない。
4. 以下の契約に沿ってひな形を実際のゲームに置き換える。`mise run playtest -- doctor <game>` で定義を検査し、新しい run 名で再実行する。最後に `mise run check` を通す。

## ゲーム内に置くもの

すべて `games/<game>/playtest/` に置く。ほかのゲームの操作名を共通ランタイムに追加しない。

| ファイル | 決めること |
|---|---|
| `config.json` | `roles` は席名、`personas` は人物ID、`offsets` は秒単位の補正。`variants` はモード名の辞書。`sources` には参照するゲームコードを `../src/…` で含める。 |
| `<persona>.json` / `motives.json` | `style` と `reaction`（秒）、人物IDごとの動機。アダプター固有の設定は人物ファイルに追加できる。 |
| `agent.txt` | プレイヤー向けに目的、見える情報、操作の効果、終了条件を記す。将来の配置や推奨手順は書かない。 |
| `agent.luau` | ゲームを進め、自席の観測と合法な操作を提示し、選ばれた操作だけを入力へ変換する。 |
| `decision.json` | 下位モデル向けの観測の意味、質問、候補の効果。`version: 1`。イベント名は席ごとに一意にする。 |
| `visual.py` | 画像プリセットを使う場合のみ。`render(path, mode, request)` が自席のPNGを保存する。 |

`flows` はゲーム固有の実験名と条件の対応表。端末ごとに異なる重みのパスやポートは CLI で渡す。

```json
{
  "flows": {
    "reference": {"preset": "worker-direct", "variant": "Example", "trial": 0},
    "choice": {"preset": "local-hierarchical", "variant": "Example", "trial": 0, "encoding": "semantic"}
  }
}
```

`trial` は人物IDの順序付き直積に各 offset を並べた0始まりの番号。`plan` で割当を確認する。`encoding` は階層型のみ `semantic` に変更可能。省略時は `raw`。固定操作の `autoplay` には別途 `driver` と replay 用の実装が必要。Studio を使うときは `SKILL.md` の接続手順に従う。

## アダプターの境界

- Lune の引数はモード、席別の人物設定JSON、offset、初期観測要求。標準出力にログを混ぜず、1行ごとにJSONを送る。画像＋階層型の `intro` では最初に `{"event":"start","view":{...}}` を送り `Ready` を待つ。ここでは全員に公開できる情報だけを渡す。
- 各判断は `role`, `event`, `view`（`elapsed` は経過秒、小数3桁）, `actions`, `question`, `budget`（入力期限までの秒）, `epoch`（戦略の有効区間）, `replan`（方針更新の要否）を渡す。実時間では期限超過時に `Wait` を使う。方針更新はその場の操作後に非同期で行う。
- `decision.json` の各イベントは `role`, `task`, `question`, `fields`（公開フィールド→意味）, `actions`（操作ID→効果）を持つ。任意の `values` で表示文字列を意味に置き換える。候補2〜26個。実際に選べる候補だけを提示する。秘匿情報は `view` 自体に入れない。下位の絞り込みは上位や画像への漏洩を防がない。
- `semantic` は下位だけに作用する。上位戦略、公開した事実、候補の効果から採点し、確率を元の操作IDに戻す。`decisionInput` と `candidateMap` がログに残る。下位が間違っても操作を補正しない。
- 戻った操作IDが候補内か確認する。`events` には `{role, at, kind, value}` の形で選択 `decisionInput` と実入力 `input` を別々に記録する。全席に見せる結果だけ `role="team"` にする。全席に少なくとも1回の判断機会を用意する。
- 最終行は `{"result":{"mode":"Example","elapsed":2,"clear":true,"score":2,"events":[...]}}`。ライフや被弾数は必須ではない。失敗も評価対象にし、自動所見と本人の評価は分ける。

## 学習せずに表現を比較する

`doctor` は静的検査。席別の情報漏洩や操作の対応はテストと実走でも確認する。下位の採点を比較するときは完了済みの Worker Direct 試行を使う。

```sh
mise run playtest -- doctor tandem-rails
mise run playtest -- flow tandem-rails local-01 --flow local
mise run playtest -- flow tandem-rails nano-01 --flow local --nanojev build/nanojev
ref=captures/playtest/tandem-rails/worker-direct-v2/agent/novice-child-regular-adult-1
uv run scripts/play_probe.py games/tandem-rails/playtest "$ref" build/qwen-01.json
uv run scripts/play_probe.py games/tandem-rails/playtest "$ref" build/nano-01.json --nanojev build/nanojev
```

記録済み操作で同じ観測と最終結果を再現できないときは比較を中止する。採点時は記録された選択や事後の意図を渡さず、自席の動機を固定する。`raw` と `semantic` を交互に先に呼ぶ。出力は新しいファイル名を使う。

一致数は正答率ではない。異なる操作でも成功する場合がある。採点時間にロード、上位判断、ゲーム入力は含まれない。別ペルソナ、未使用の試行、異なるゲームで確認するまでは、この結果を汎化性能や学習の根拠にしない。
