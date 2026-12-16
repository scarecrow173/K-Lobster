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

## 時刻と診断フィールド

- Tandem Rails の Lune アダプターは 1/30 秒刻みで進行する。`view.elapsed` はゲーム開始からの予定時刻で、実時間方式ではランタイムの開始時刻にこの相対秒を足したものを予定の実時刻として扱う。`startLagSeconds` は採点開始の実時刻から予定時刻を引いた秒で、30Hz の予定進行より採点が遅れたかを示す。
- 時間制限のある操作では `actionWindows` を判断 JSON の最上位に置く。`start` と `duration` はその判断が表示された時点からの秒。`view` には入れず、semantic 変換では操作IDや生の対応表を送らず効果の説明へ時間だけを追加する。`windowTarget` と `targetLabel` があるときは impact などの目標時刻を使い `starts 400 ms before impact, ends 450 ms after impact` のような相対表示にし、なければ `[開始, 終了) s` の絶対区間にする。
- 判断ログの `pendingStrategies` は採点開始時点で未完了の非同期戦略更新数、`deadlineCause` は期限超過の分類。`lateStart` は採点前に期限を過ぎ、`scoring` は採点が期限に間に合わなかったか完了が期限を超えた場合。`missedDeadline` が false の通常入力では `deadlineCause` は null。
- `pendingStrategies` だけからGPUやWorkerの競合と断定しない。戦略生成の長さ、OS scheduling、下位推論、Python の待機などでも値は変わる。`startLagSeconds`、`inferenceSeconds`、サーバー側の応答時間を一緒に確認する。

## 合成ベンチ

`bench --factor NAME` はゲーム別 `factors.json` の1条件だけを適用する。例: `{"short":{"event":"match","field":"question","value":"Which shape do you see?"}}`。変更対象は質問 `question`、全候補の説明 `criteria`、直前操作の有無 `rememberAction`、公開フィールドを隠す `hide`、ペルソナ別の優先事項 `priorities` のいずれか。`--aliases` や `--reference` とは併用不可。元のケースを固定し、変更内容は結果の `factor` に記録する。

`bench --aliases` は公開された文字列を `decision.json` の `values` で置換する比較条件。`compare --save` は候補側の `vs-<baseline>.json` に差分を保存する（上書き不可）。

`bench --experiment NAME --order-seed 101` は `experiments.json` の `primary` と `guardrails` を測定前に固定する。同じ実験と候補順のシードで基準と候補を測定し、`compare --save` で比較する。指定しないと従来の判定を使う。`accept:イベント` は許容操作、`contrast:イベント` は `high` と `low` の対象操作の選択差、`personas:イベント:基準:比較` は比較側から基準側を引いた選択差を測る。主要指標または監視指標が1件でも低下すれば FAIL。低下なしで主要指標が改善すれば PASS、それ以外は INCONCLUSIVE。

シードは候補の順序だけを変える。同じ局面の繰り返しを独立試行として数えない。`paired` はシナリオごとの平均差と、差のないシナリオを除いた両側符号検定を示す。非同点が2件未満なら p 値は `null`。検定は独立したシナリオを仮定する参考値で、合否には使わない。

```sh
mise run playtest -- bench-doctor tandem-rails
mise run playtest -- evaluate-harness tandem-rails
HF_HUB_OFFLINE=1 mise run playtest -- bench tandem-rails before
HF_HUB_OFFLINE=1 mise run playtest -- bench tandem-rails after --decider build/deciders/d3-nano
mise run playtest -- compare tandem-rails after --baseline before
```

`init` が作る `benchmark.json` は開発用の合成シナリオ。`decision.json` のイベント・公開フィールドと `motives.json` の動機を参照し、`steps` に観測を順に書く。`rememberAction: true` なら同一シナリオ・席・条件の直前の選択だけを引き継ぐ。観測は固定で、選択によるゲーム状態の遷移はない。評価ラベルを質問や `view` に書かない。

`accept` は許容操作。`target` は正解ではなく、`contrast.high` と `contrast.low` の間で選択が増えると予想する操作。実験前に仮説と比較条件を決め、同じケースで一要因だけ変える。`compare` は許容操作の取りこぼし、または high と low の選択差の低下が1件でもあれば FAIL (終了値1)。低下なしで選択差が改善すれば PASS。target がない課題では許容操作の改善で判定する。変化なしは INCONCLUSIVE。動機別の分布、確率差と時間は診断用。有限の課題に限定した判定で、統計的有意性や人間との一致は示さない。

結果は `captures/playtest/<game>/<run>/benchmark.json`。`--reference wait` は無操作、`first` は先頭固定、`blind` は動機を伏せたモデル。`evaluate-harness` は固定方策の劣化を検出できたときに成功する。停止時計での採点なので実走の入力期限は別に測る。

### 戦略操作と即時操作の分離

`routing.json` の `{"strategic":["vote","choose"]}` は上位モデルに任せるイベント名。`decision.json` のイベントの一部だけを指定する。`--split-decisions` では上位のローカル llama.cpp が自席の方針・ルール・公開観測から候補を1トークンで採点し、それ以外を D3-Lite が採点する。実走は local 階層型・raw・decider 専用。戦略更新と上位の採点は同じサーバーを使う。期限切れは Wait、入力期限の延長なし。記録の decisionTier と missedDeadline を併せて見る。既定は全操作を下位で採点する。

`--intent-memory` は `--split-decisions` と併用しない。上の設定では `vote` と `choose` だけに席別の意図を加え、すべての候補を下位モデルで採点する。下の例の `--split-decisions` を置き換えて比較する。実走では開始前に意図を作り、`replan` の操作後に自席の観測と履歴で非同期更新する。更新中は直近の方針を使い、区間がずれた回答は破棄する。`decisionTier` が `intent` の行で `strategy.intent` と `missedDeadline` を確認する。ベンチでは席と動機の組ごとに初期意図を一度だけ生成する。判断時間に生成時間は含めず、失敗後の更新は評価しない。

`bench --intent-probe generated` は `intents.json` の tradeoff と outcomes を使い、席・動機ごとに上位モデルが優先する結果を選ぶ。expected は評価用で、`intentChecks` は席・条件ごとに一度だけ数える。Tandem Rails では `--experiment split` で同じ候補順の `--intent-memory` と比較する。下位だけを調べる場合は `--experiment intent-control --intent-probe neutral` を基準に `text` と `fields` を測る。対象イベントの low/high から目標の違いと操作履歴を取り除き、同じ文言を文字列または priority フィールドで渡す。これらは対照実験であり、ペルソナの再現とは区別する。

```sh
HF_HUB_OFFLINE=1 mise run playtest -- bench tandem-rails split-base --experiment split --order-seed 101
HF_HUB_OFFLINE=1 mise run playtest -- bench tandem-rails split-candidate --experiment split --order-seed 101 --split-decisions --port 18089
mise run playtest -- compare tandem-rails split-candidate --baseline split-base --save
HF_HUB_OFFLINE=1 mise run playtest -- agent tandem-rails split-live --preset local-hierarchical --variant Hybrid --trial 10 --port 18089 --split-decisions --defer-assessment
```

停止時計の bench は動機をそのまま方針に使う。実走は上位が方針を生成する。bench のみ `--sample strategic --draw-seed 101` または `--sample all --draw-seed 101` で候補確率から抽選できる。同じステップ内の全動機で同一の乱数を用いる。モデルの確率を人間の行動頻度とみなさない。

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

OpenJev は記録の比較と live の階層 Agent の下位採点に使う。別環境に `ejhshen/OpenJev` (`0a651ed670ce38ff9908285b4396d3b8d5eabe29`) を入れ、`shenjunhao/OpenJev-4B` (`c02e46226549a64cc814716ad3b8e658ed977330`) をローカルに配置し、`python -m openjev.cli validate-artifact build/openjev/model` で検証する。`expanded` 方式で採点する。GPU メモリを空けてから実行する。

```sh
HF_HUB_OFFLINE=1 mise exec -- build/openjev/venv/Scripts/python.exe scripts/play_probe.py games/tandem-rails/playtest "$ref" build/openjev-01.json --openjev build/openjev/model
mise exec -- python scripts/play_reserve.py captures/playtest/split-01.json --development "$ref" --reserved "$reserved"
```

分割は試行単位。ゲームと席別のペルソナの組が同じなら、モードや時差が違っても両側に入れない。評価用の判断内容を調整に使う前に、ファイルのハッシュを保存する。Local Direct は Worker の回答ではない。新しいゲームへの汎化を検証する場合は、そのゲーム全体を評価用に残す。

live では OpenJev を GPU 専用にし、上位の llama.cpp は `-ngl 0` の CPU 専用で別ポートに起動する。`--openjev` にはモデルと venv をまとめた bundle を指定する。`startup.json` の `loadAndWarmupSeconds` はロードと warmup の時間で、各ターンの `inferenceSeconds` には含めない。

```sh
mise run playtest -- agent tandem-rails openjev-live --preset local-hierarchical --variant Hybrid --trial 10 --encoding raw --port 18089 --openjev build/openjev
```

階層型の既定は build/deciders/d3-lite。従来の llama.cpp 採点は --choice-port 18087 を明示する。`--decider` は検証済みのローカル decision bundle を下位採点に使う。bundle は `<id>/model` と `<id>/model.verify.json` (`verified: true`) を持ち、d3-* は共有の `build/deciders/d3/venv`、それ以外は bundle 内の `venv` で実行する。重みだけでなく bundle 内の Python コードも実行するため、検証済みで信頼したローカル model code だけを置く。Hugging Face へ再取得しないよう `HF_HUB_OFFLINE=1` で実行する。Strands は base を Hub id で解決するため `HF_HOME=build/deciders/strands/hf-cache` を設定する。CLM と d3-flash は NF4 (4bit) で読む。

```sh
HF_HUB_OFFLINE=1 mise run playtest -- agent tandem-rails d3-nano-live --preset local-hierarchical --variant Hybrid --trial 10 --encoding raw --port 18089 --decider build/deciders/d3-nano
HF_HUB_OFFLINE=1 build/deciders/d3/venv/Scripts/python.exe scripts/play_probe.py games/tandem-rails/playtest "$ref" build/d3-nano-01.json --decider build/deciders/d3-nano
```

`--prewarm-choice` は実時間かつ別ポートの llama.cpp 下位採点だけに使う opt-in。待ち時間の一部で合成 warmup を実行するため、余分なエネルギーと GPU 時間を使う。実際のターンや席のデータは早送りしない。warmup が期限を超えると、そのターンは missed deadline になる。

`--prewarm-decider` は実時間の D3 専用。1秒以上の空きがあれば予定時刻の250ms前にダミー採点し、入力期限は延ばさない。

速度計測はローカル階層型で --defer-assessment を付ける。result.json と席別ログを保存し、体験評価は行わない。同じ条件でフラグを外すと評価を実行する。mise exec -- python scripts/play_latency.py <試行ディレクトリ> で期限超過数と期限内のみの中央値・p95を確認する。

記録済み操作で同じ観測と最終結果を再現できないときは比較を中止する。採点時は記録された選択や事後の意図を渡さず、自席の動機を固定する。`raw` と `semantic` を交互に先に呼ぶ。出力は新しいファイル名を使う。

一致数は正答率ではない。異なる操作でも成功する場合がある。採点時間にロード、上位判断、ゲーム入力は含まれない。別ペルソナ、未使用の試行、異なるゲームで確認するまでは、この結果を汎化性能や学習の根拠にしない。
