# Tandem Rails 仮想プレイヤーの一巡メモ

2026-12-17。以下は試作の再評価用。ゲームの移行審査とは別に扱う。

| 段階 | 今使えるもの | 保留点と再評価の条件 |
|---|---|---|
| A | 席別の観測と採点ラベルの分離 | 新しい観測経路でも相手の非公開情報が判断に入らないか確認する。 |
| B | 意図を質問と候補説明に反映する合成比較 | 候補順101では提案差なし。経験ありでも同じ偏りが残る場合に再検討する。 |
| C | 自席の直近の経験、信念、知識の更新 | 誤解を訂正できるか、未知の場面で試す。 |
| D | ライフ減少後の振り返り | 同じ局面で失敗の有無だけ変えて次の行動を比べる。最終被弾後に次の観測がない場合は別扱い。 |
| E | Studioの連続画像をWorkerに渡し、席別の操作だけを送る | 通信の模擬試験のみ。実機の応答時間、ラウンド識別、両席の同時運転を確認する。 |
| F | 合図の見落としと入力の取りこぼしを別々に再現 | 確率は仮定。押し間違いや視線モデルは人間の記録から必要性を判断する。 |
| G | 感情と相棒への信頼を席別に更新 | 正しい合図と誤った合図の履歴で行動を比較する。 |
| H | 両者が再挑戦を選ぶと経験を引き継いでもう一度走る | 上限は再挑戦1回。途中離脱や長期継続は未測定。 |
| I | 記録済みの防御機会に合図の遅延を加え、最速入力でも間に合わない局面を抽出 | 実ゲームの変更ではない。残り秒数は丸め済み。境界付近は実走で確認する。 |
| J | 同一観測での選択一致率と人間のイベント別反応時間中央値 | 実測ログ未収集。別の参加者で改善を確認するまで既定値に反映しない。 |

## 再現

ローカル推論の準備は agentic-playtest の手順に従う。各行は独立した Git Bash の例。実行名は毎回変える。

```sh
KL_EXPERIENCE=1 mise run playtest -- agent tandem-rails memory01 --preset local-direct --variant Hybrid --trial 10
KL_ATTENTION_LOSS=0.1 KL_MOTOR_LOSS=0.05 KL_LOSS_SEED=101 mise run playtest -- agent tandem-rails motor01 --preset local-hierarchical --variant Hybrid --trial 10
```

## ローカル階層型の統合と実走

Direct は停止時計で経験を更新する。Choice は自席の観測から見落とした合図を除き、同じ観測を経験更新と採点に使う。上位モデルは席別の経験のコピーを更新して戦略と意図を作る。実時間では下位モデルが直近の採用済み戦略で入力を選ぶ。区間が変わった後に届いた戦略と経験は破棄する。入力期限と操作失敗を判定した後、実行した操作を自席の履歴に残す。Studio の画像 Worker はこの数値観測経路とは別に扱う。

```sh
mise run playtest -- agent tandem-rails unified-control01 --variant Hybrid --trial 10 --preset local-hierarchical --intent-memory
KL_EXPERIENCE=1 mise run playtest -- agent tandem-rails unified-memory02 --variant Hybrid --trial 10 --preset local-hierarchical --intent-memory
```

再実行時は新しい run 名を使う。Qwen3-4B と D3-Lite の組み合わせで、注意漏れと操作失敗の注入は無効。両席の判断ログを集計した。

| 条件 | 得点 | 期限超過 / 判断 | 採用した経験更新 |
|---|---:|---:|---:|
| 対照 | 8650 | 0 / 80 | 0 |
| 経験あり | 8650 | 0 / 80 | 17 |
| 両席が再挑戦を選び経験を継承 | 8200 | 1 / 80 | 12 |

全走で完走した。対照と経験ありの初回は席、判断順、イベント、観測、候補が一致した80件すべてで操作も一致した。再挑戦と対照で同じ条件の32件では1件が異なった。期限超過もあり、経験や信頼が行動を変えたとは判定できない。次は同じ観測で相棒の合図の履歴だけを変えて比較する。人間の記録による校正は未実施。

初回の `unified-memory01` は意図生成が途中で切れて中断した。経験ありの生成上限を128から512トークンに変更し、新しい run で再試行した。中断分は表に含めていない。

## 操作知識の表現実験（K・L・P）

`uv run scripts/play_learning.py build/learning03.jsonl` で新規記録し、`uv run scripts/play_learning.py report build/learning03.jsonl` で集計する。再走時は別名を使う。Qwen3-4B-Q4_K_M に X/Y のどちらでジャンプするかを質問した。正解と条件名は送らない。ボタン割当と表示順を反転した各4件。各問は独立し、retry は同じ観測を繰り返し提示しただけで長期保持の測定ではない。

| 表現 | 初回観測後 / 4 | 割当変更後 / 4 | 逆順 / 4 |
|---|---:|---:|---:|
| なし | 2 | 2 | 2 |
| 文章 | 4 | 1 | 1 |
| 離散状態 | 3 | 2 | 2 |
| 回数 | 3 | 2 | 2 |
| 全履歴 | 4 | 0 | 0 |
| 状態と直近2件 | 3 | 3 | 3 |
| 直近2件 | 4 | 4 | 4 |

変更後と逆順は割当反転を含めると同じ問題集合で、独立した追試ではない。直近2件はこの課題では両ボタンの最新結果を必ず含む。古い観測しかない条件では直近2件も全問不一致。未知条件では全方式で unsure が0件。モデルの選択だけから理解を推定しない。順序を捨てる回数集計は変更の前後を区別できない。次は同一ボタンの連続入力や不明瞭な結果を含め、操作別の最新観測と比較する。推論時間は人間の操作速度に換算しない。

## 条件によって変わる操作

`uv run scripts/play_context_probe.py build/context01.jsonl` で新規記録し、
`uv run scripts/play_context_probe.py report build/context01.jsonl` で集計する。
各配列は通常割当の正答数、逆割当の正答数、両条件とも正解した組数（各4組）。

Qwen3-4B に部屋A・Bでの4件の履歴から理解を文章化させ、部屋Cで同じボタンを押した結果を予測させた。各組で観測順と効果の割当を反転した。生成した文章は2方式で共有した。

| 記憶 | XX/YXの後のY | 走行/静止中のX | 物/人の近くのX |
|---|---:|---:|---:|
| 直近2件 | 4/8 | 4/8 | 4/8 |
| 全4件 | 8/8 | 8/8 | 8/8 |
| 生成した理解 | 7/8 | 5/8 | 8/8 |
| 理解と直近2件 | 8/8 | 8/8 | 8/8 |

直近2件には一方の条件しか残らない。生成文が無関係な部屋の違いを原因に挙げた例があり、予測の正答だけでは理解の正確さを保証できない。入力列の境界と状況は提示済み。実時間での連続入力、条件の自動抽出、複数対象の優先順位、人間との一致は測っていない。

## 区切りのない入力からの発見

```sh
uv run scripts/play_discovery.py build/discovery04.jsonl
uv run scripts/play_discovery.py build/discovery05.jsonl --window
uv run scripts/play_discovery.py report build/discovery04.jsonl
uv run scripts/play_discovery.py report build/discovery05.jsonl
```

Qwen3-4B に20入力の各結果を提示し、初期状態から光る最短入力列を尋ねた。正解の長さは示さない。別課題では2条件ずつの観測から3条件同時の優先順位を推測させた。単発失敗では従来の割当を維持し、変更では反転後の観測を2組与えた。表は discovery04 の完全一致数。

| 記憶 | 入力列 /4 | 優先順位 /6 | 単発 /2 | 変更 /2 |
|---|---:|---:|---:|---:|
| 全履歴 | 0 | 2 | 2 | 1 |
| 生成文 | 0 | 2 | 1 | 0 |
| 生成文と直近2件 | 0 | 3 | 1 | 1 |

各入力に直前最大4入力を添えた discovery05 でも入力列は全方式0件。ほかの課題は同じ入力を再使用しており独立の証拠ではない。優先順位では同じ入力でも複合方式が2件に変わった。

対照として、光った全時点に共通し、光らなかった時点に現れない最短の末尾列を探索すると4件とも復元できた。これは決定的な末尾規則を仮定した診断で、モデルには渡していない。仮の受付間隔250msでこの列を再生すると、間隔150/150msは4件成功、150/350msは0件。人間の技能や反復による上達を測った値ではない。

## 説明の提示と経験

末尾探索は上記の過去の対照実験のみ。現在の集計とプレイヤーからは除外した。

```sh
uv run scripts/play_discovery.py exposure build/exposure02.jsonl
uv run scripts/play_discovery.py exposure-report build/exposure02.jsonl
KL_EXPERIENCE=1 KL_MANUAL=L4 KL_READING=skip mise run playtest -- agent tandem-rails guide-skip01 --preset local-direct --variant Hybrid --trial 10
KL_EXPERIENCE=1 KL_MANUAL=L4 KL_READING=read mise run playtest -- agent tandem-rails guide-read01 --preset local-direct --variant Hybrid --trial 10
```

再実行には新しい名前を使う。合成実験では説明なし、存在、概念、入力例、時間付き手順の5条件。説明は開始時のみ提示し、以後は固定の観測列から生成したメモと直近2件で回答する。本人の回答が次の観測を変える実験ではない。初回の生成中断分は除外した。

Qwen3-4B は任意選択16件すべてで読む方を選んだ。指定して読ませた場合、開始時の完全一致は入力例4/4、時間付き3/4、ほかは0/4。10入力後も20入力後も全条件0件。メモへの要約で何が残るかと、手順を使えるかは別に検証する必要がある。

Tandem Rails では manual.json の L0（目的のみ）から L4（合図と操作手順）までを指定する。両席とも read は毎回説明を参照可能、skip は目的のみ。質問・候補説明を除外するが操作名や公開観測は見える。既定の実行は変更しない。

初回と再挑戦の合図選択数は read が9/9、15/15、skip が17/19、4/5。分母は両席で Ping 系操作が選べた判断数。全走未完走。合図の正しさや実際に届いたかはこの数から判断できない。1組の結果で説明の効果は確定しない。

## Studio と人間ログ

Studio は studio-connect で接続し、実行中のマルチプレイのクライアントと席を確認する。各席で生成された `worker/spec.md` を画像対応Workerに渡す。

```sh
mise exec -- uv run scripts/play_screen.py CLIENT_ID Front screen01 --player Player1 --frames 30
```

`trace` は自律プレイの `Front.jsonl`。遅延なしを対照にする。

```sh
python games/tandem-rails/playtest/audit.py "$trace" --delay 0
python games/tandem-rails/playtest/audit.py "$trace" --delay 1
python games/tandem-rails/playtest/audit.py "$trace" --human human.jsonl
```

人間ログは同じ判断機会を人に提示した記録。1行1件のJSONで、`turn` は元ログの1始まりの行番号。`role`, `event`, `view`, `actions` は提示内容、`action` は本人の選択、`reactionSeconds` は提示から選択までの実測秒数。`Wait` は一致率に含み、時間の集計から除く。モデルの回答は人に見せない。
