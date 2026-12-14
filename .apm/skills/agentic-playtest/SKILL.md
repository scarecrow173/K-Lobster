---
name: agentic-playtest
description: K-Lobster で AgentBridge と複数 Worker を使い、Tandem Rails などの遊び方を計画・実行・回復・集計するときに使う。
---

# Agentic Playtest

Lune は Round を直接実行し、Studio は各クライアントの AgentBridge を通して操作する。どちらもペルソナごとの固定ルールで動く。Worker の感想は人間のプレイ結果とは区別する。

## 計画とローカル検証

1. `mise run playtest -- plan tandem-rails pilot` は `captures/playtest/tandem-rails/pilot/plan.json` を書く。
2. 変更前は `mise run playtest -- replay tandem-rails before`、変更後は `mise run playtest -- replay tandem-rails after --baseline before` を実行し、Lune シミュレーションを分ける。
3. 同じ run 名では sources が変わっていないときだけ、欠けているか invalid な trial を再開する。sources が変わったら新しい run 名にする。
4. 計画は順序付きの役割席へのペルソナ積である。`A=x,B=y` と `A=y,B=x` は別で、同じペルソナが複数席に入る組み合わせも含む。offsets は秒単位の仮説であり、計測済みの人の反応ではない。report は全体・team・role・persona に分かれ、hitRate の分母は延べ hazards である。

## Studio での実行

1. 最初に [studio-connect](../studio-connect/SKILL.md) に従い、MCP の list と現在 source を確認する。`mise run playtest:studio -- list` で Edit ID を確かめ、`mise run playtest:studio -- start <edit-id> tandem-rails 2` は一度だけ実行する。
2. 起動前後の差分と `get_studio_state` で server と client を特定し、各 Client で次を実行する。

```luau
local r=game.ReplicatedStorage; r.__K_LOBSTER_AGENT:Invoke("observe"); return game.HttpService:JSONEncode({player=game.Players.LocalPlayer.Name,view=r.TandemView:Invoke()})
```

`solo`、役割違い、client/player の重複、件数の曖昧さがあれば進まない。1 組で同時に実行する対戦は 1 つだけにし、各対戦の round 終了を待つ。

3. Orca orchestration ガイドを呼び、次で trial の Worker 仕様を作る。

```sh
mise run playtest -- specs tandem-rails pilot --trial 16 --clients <front-id> <rear-id> --worker-guide <absolute-poteto-worker.md>
```

生成された 2 個の `.md` はガイドの parallel-start reference に従い、`--environment local --worktree current --agent devin` で並列に一度だけ起動する。起動を retry しない。

## 集計と回復

`replay` と `report` は各試行の席別所見を実行先の `feedback.md` と `feedback.json` に保存する。失敗したラウンドも含む。`seat` と `collect` はログ取得時点で `<役割>.auto.json` を保存する。これはイベントから自動作成した所見なので、Worker が書いた `<役割>.feedback.json` と区別する。試行後に `report` を実行すると、両方をまとめて読める。

`mise run playtest -- report tandem-rails pilot` は `studio.json` を書く。`mise run playtest -- report tandem-rails pilot --baseline live-before` で完了した試行の ID が一致する場合だけ比較できる。Studio では障害の総数を記録しないため、被弾率ではなく被弾数を比較する。pending trial を繰り返す。arm 後に同じ session の client だけが切断されたときは、次の trial へ進む前に次で回収する。

初回は進行中のラウンドが終わるまで seat が待機する。両席の準備中に Front が中断した場合は、同じクライアントで同じ seat コマンドを再実行する。再開時に送信済みの Restart は再送しない。collect は結果の読み取り専用。

```sh
mise run playtest -- collect tandem-rails pilot --trial 16 --role Rear --client <rear-id>
```

それ以外の失敗や、同じクライアントで再開できない場合は、fresh run と fresh multiplayer test にする。終了するときは自分の server だけを次で止める。

```luau
local t=game:GetService("StudioTestService"); assert(t:GetTestArgs()=="KL-play"); t:EndTest("done")
```
