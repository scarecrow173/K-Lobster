---
name: agentic-playtest
description: K-Lobster で新しいゲームの Agentic Playtest を導入し、ペルソナ・観測・操作・実行フローの定義、Worker やローカルモデルの試行、復元、比較を行う。
---

# Agentic Playtest

初めてのゲームへの導入、操作や観測の追加、モデルの比較には [ゲーム別アダプターの作り方](ADAPTER.md) を使う。
既存の設定は `mise run playtest -- doctor <game>` で確認し、`mise run playtest -- flow <game> <run> --flow <name>` で呼び出す。

体験評価は `agent` を使う。`replay` と Studio の `specs` / `seat` は固定ルールの AutoPlay。Worker が感想を書いても自律操作として数えない。

## ベンチ

[ゲーム別アダプターの作り方](ADAPTER.md) の benchmark.json を使う。改善前に bench-doctor と evaluate-harness を実行し、bench で基準を保存。変更後は新しい名前で再測定して compare で比較する。

## 自律プレイ（Lune・ローカル推論）

1. llama.cpp の `llama-server -m Qwen3-4B-Q4_K_M.gguf --alias local --host 127.0.0.1 --port 18087 -ngl 99 -c 16384 -np 1 --jinja --reasoning off` を別ターミナルで起動する。モデルと実行ファイルは別途用意する。接続はループバック限定。推論に失敗しても固定操作に切り替えない。
2. `mise run playtest -- agent tandem-rails pilot-ai --variant Hybrid --trial 10` で指定した1組を遊ばせる。前席と後席は同じモデルを別の会話で使い、観測と直近の行動は自席に限定する。判断中はゲーム内時計を止める。入力遅延は仮定値で、画面認識・実時間の反射神経・人間の感情は測れない。
3. `captures/playtest/tandem-rails/pilot-ai/agent/novice-child-regular-adult-1/` の `Front.jsonl` と `Rear.jsonl` が判断、`result.json` が実入力と結果。`feedback.md` は自動所見、`assessment.md` はモデルの席別評価。意図と実入力が矛盾したら記録を優先する。
4. 改善後に `mise run playtest -- agent tandem-rails revised-ai --variant Hybrid --trial 10 --baseline pilot-ai` を実行し、`assessment.json` の `comparison` を席別に確認する。1組の結果を全体に一般化しない。

同じゲーム内容での再試行は `accepted: null`。判定対象は Round と GameConfig の変更。操作・評価手順やペルソナが異なる試行は比較しない。完了分は上書きしない。モデル評価だけ中断した場合は同じコマンドで結果を再利用する。プレイ中断には別の run 名を使う。

[PREFER §3・付録B](https://arxiv.org/html/2610.19213) の軌跡、総合と12軸の独立評価、改善目標、再評価を採用。ここではモデル自身が席別の目標と方向を選ぶ。目標軸が指定方向に変化し、総合も上がったときに限り改善候補とする。論文の他ゲームを使った回帰モデルや反復採点の中央値は使っていない。原論文の実験の再現ではない。

## プリセット

`mise run playtest -- agent tandem-rails demo --variant Hybrid --trial 10 --preset worker-visual` のように1試行ずつ指定する。プリセット使用時は `--brain` `--decision` `--clock` を併記しない。

| プリセット | 判断 | 観測・時計 |
|---|---|---|
| `autoplay` | 従来の固定操作を1試行 | データ・固定ステップ。出力は replay 形式 |
| `local-direct` | ローカルLLM | データ・停止 |
| `worker-direct` | 席別Worker | データ・停止 |
| `local-hierarchical` | ローカルLLM → Choice | データ・実時間の入力期限 |
| `worker-hierarchical` | Worker → Choice | データ・実時間の入力期限 |
| `worker-visual` | 席別Worker | 画像と選択可能な操作・停止 |
| `worker-visual-hierarchical` | Worker → Choice | 上位は画像＋データ、下位はデータ・実時間の入力期限 |

Worker を使うときは実行開始後、生成された `workers/<role>/spec.md` をそれぞれ別のローカルOrca Workerへ `orca orchestration worker-start --environment local --worktree current --agent devin --spec-file <spec.md>` で渡す。画像対応の Worker は質問にある自席の PNG を開く。`frames/` はゲーム別 `visual.py` が Lune の観測から描いた図であり、Studio のスクリーンショットではない。直接操作中の Worker には状態の数値や相手の観測を別途送らない。評価時は自席の軌跡を参照する。画像＋データ方式では初期戦略と更新時に画像を渡す。実時間の入力に遅れた場合とモデルが Wait を選んだ場合を `missedDeadline` で区別する。

### ローカルの下位モデル

階層型の既定は build/deciders/d3-lite。従来の llama.cpp 採点は --choice-port 18087 を明示する。代わりに `--nanojev build/nanojev` を指定すると [C-Tianyu/NanoJev](https://huggingface.co/C-Tianyu/NanoJev/tree/unified-games-v1) の Choice ヘッドで候補全体を一括採点する。Jev のアカウントは不要。CUDA と BF16 に対応する GPU が必要。`local-hierarchical` は上位用に llama.cpp も起動する。`worker-hierarchical` と `worker-visual-hierarchical` は d3-lite または NanoJev 選択時に llama.cpp 不要。

以下は Windows の準備例。公開モデルの Python 実装を実行するため使用する版を確認する。

```sh
uv venv build/nanojev/venv --python 3.14
uv pip install --python build/nanojev/venv/Scripts/python.exe torch==2.14.0 --torch-backend=auto
uv pip install --python build/nanojev/venv/Scripts/python.exe transformers==5.17.0 safetensors==0.8.0 numpy==2.5.3
uvx --from huggingface-hub hf download C-Tianyu/NanoJev --revision 047b927b30882a1138fc504821b82ac145a4b81a --local-dir build/nanojev/model --include 'best.safetensors' 'config.json' 'backbone_config/*' 'tokenizer/*' 'source/scripts/predict_toy_decisions.py' 'source/scripts/train_toy_decisions.py' 'source/LICENSE'
mise run playtest -- agent tandem-rails nano --variant Hybrid --trial 10 --preset local-hierarchical --nanojev build/nanojev
```

## 判断と時計の選択

- `--brain local`（既定）と `--brain worker` は、直接操作または戦略更新とプレイ後の評価を担当する。`--decision direct`（既定）は判断ごとに時計を止める。Worker Direct にはローカル推論サーバー不要。
- `--decision choice` は上位の方針と現在の自席の観測から選択肢を採点する。既定の下位は `build/deciders/d3-lite` で、`--choice-port` を明示した場合だけ従来の llama.cpp 1トークン採点を使う。Jev 本体ではなく [Choice](https://docs.typesafe.ai/primitives/choice) と [公開実装の考え方](https://blocks.ai/blog/jev-open-model-doom) を参考にした方式。確率は候補間の相対値で、成功率ではない。
- `--clock realtime` は Choice 専用。Lune の入力機会を実時間に合わせ、指定の反応時間に間に合わない入力を Wait として記録する。上位は分岐で非同期更新し、現在の区間を過ぎた回答は破棄する。既定の `--clock paused` は分岐で方針の更新を待つ。どちらも Studio の描画やネット遅延は測らない。
- 例 `mise run playtest -- agent tandem-rails worker-a --variant Hybrid --trial 10 --brain worker`。実行中、Orca の別々の Worker に自席の `captures/playtest/tandem-rails/worker-a/agent/novice-child-regular-adult-1/workers/<role>` だけを指定する。各自 `python scripts/play_worker.py PATH` で初回の質問を受け、`python scripts/play_worker.py PATH ID ACTION INTENT` または `python scripts/play_worker.py PATH ID JSON` で回答し、次の質問を待つ。`done` まで繰り返す。各質問は600秒で期限切れ。応答を自動生成するスクリプトや相手のログ、ゲーム実装は使わない。Worker 自身が評価も担当するため、総合と各軸の評価には会話履歴の影響が残る。

Worker Direct がプレイ中に中断した場合は別の run 名で同じ条件と --resume-from <旧run名> を指定する。旧記録を上書きせず各席の観測と操作候補が一致するところまで再現し、新しい workers/<role>/spec.md から再開する。failed=true は中断であり、ゲームの敗北や正常終了とは異なる。

参考資料と、ここで区別するもの

- [MeepleLM](https://arxiv.org/abs/2601.07251) はルールからの事前評価。`agent` は実際に選んだ操作と結果を使う。
- [LLMによる難易度測定](https://arxiv.org/abs/2410.02829)・[DRLとMCTS](https://programs.sigchi.org/chi%20play/2021/program/content/64486) の人間データとの対応はこのゲームでは未検証。AIの完走率を人間の完走率に読み替えない。
- [The Sims Mobile](https://ojs.aaai.org/index.php/AIIDE/article/view/13034) のような機構のシミュレーションと [SIMA](https://deepmind.google/blog/sima-generalist-ai-agent-for-3d-virtual-environments/) のような画面からの操作は別。Lune は実ゲームの Round を呼ぶが、画面を見ない。
- [Roblox Studio Playtest Agent](https://devforum.roblox.com/t/studio-beta-studio-assistant-mcp-playtest-agent/4566767)・[modl.ai の事例](https://modl.ai/testing-content-heavy-games-with-ai-bots) の動作検証を体験の好みの証拠にしない。

## 固定操作の計画とローカル検証

1. `mise run playtest -- plan tandem-rails pilot` は `captures/playtest/tandem-rails/pilot/plan.json` を書く。
2. 変更前は `mise run playtest -- replay tandem-rails before`、変更後は `mise run playtest -- replay tandem-rails after --baseline before` を実行し、Lune シミュレーションを分ける。
3. 同じ run 名では sources が変わっていないときだけ、欠けているか invalid な trial を再開する。sources が変わったら新しい run 名にする。
4. 計画は順序付きの役割席へのペルソナ積である。`A=x,B=y` と `A=y,B=x` は別で、同じペルソナが複数席に入る組み合わせも含む。offsets は秒単位の仮説であり、計測済みの人の反応ではない。report は全体・team・role・persona に分かれ、hitRate の分母は延べ hazards である。

## Studio での固定操作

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

## 固定操作の集計と回復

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
