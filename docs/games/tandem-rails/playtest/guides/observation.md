# Tandem Rails G1〜G9 試作と観戦ガイド

## Studio で観戦する

`mise run studio:up tandem-rails` で最新のビルドを開き、Play を開始する。
ロビーで `P` を押すと、ローカルモデルが担当した前席・後席・猫の入力を再生する。
再生は Hybrid × HybridCat 固定で、推論サーバーは不要。`V` でトロッコ、猫、全景を切り替え、`X` で終了する。

新しい判断を観戦する場合は、Studio のソロテストで `L` を押す。
モデルはローカルの llama-server（ポート 18087、別名 local）を使う。
次の一覧からテスト中のプレースの ID を取得し、別ターミナルでドライバを起動する。

```sh
mise run playtest:studio -- list
uv run games/tandem-rails/playtest/live_driver.py --studio-id <ID>
```

`L` と通常対戦の `studio-agent` は同じ `play_agent.run_session` でペルソナ、戦略、経験、試合後の評価を扱う。
既定は `--trial 10 --cat-persona cat-regular`。試合のモードと猫の種類は Studio のロビーから取得する。
`KL_EXPERIENCE=1` を指定した場合、全席が再挑戦を選ぶと次の試合を待つ。ソロ観戦では同じ条件で `L` を押し直す。
結果は `captures/playtest/tandem-rails/live-<番号>/agent/` に残る。

既定の `local-hierarchical` は3席の初期方針が揃うまで最初の質問で待つ。
以後は各席の方針を非同期に更新し、`build/deciders/d3-lite` の D3-Lite が操作を選ぶ。
上位モデルの応答中も試合は進む。操作ごとの期限は席の反応時間と試行の補正値から決まり、サーバーが試合時計で判定する。
`result.json` の `expired` はサーバー側の失効ID。`transportRejected` と重複し得るため足し合わせない。
`accepted` は入力予約の受付を示し、攻撃の成功や命中を意味しない。
従来の判断ごとに停止する方式は `--preset local-direct` で選ぶ。

Worker 版は `--preset worker-hierarchical --workers build/live01` を追加する。
新規ディレクトリ内の Front、Rear、Cat それぞれの `spec.md` を別々の Orca Worker に渡す。
上位判断は各席の Worker が担当し、操作には同じローカルの D3-Lite を使う。
各試合でドライバを起動し直し、Worker 用ディレクトリも新しい名前にする。
切断しても固定 BOT には切り替わらない。実時間モードでは未回答の入力が失効する。
プレイヤー同士の試合では、ロビーの `V` で操作席を離れて観戦する。

## 通常対戦の4クライアント評価

通常対戦では Front、Rear、Cat を実クライアント経由で操作する。[観戦専用対戦との違い](../../architecture/playtest-execution.md)を確認してから比較する。
Studio で4人のマルチプレイヤーテストを開始し、`mise run playtest:studio -- list` で Server を除く4つの Client ID を確かめ、Front、Rear、Cat、Spectator の順に渡す。
席への参加、猫の種類の選択、Hybrid の開始、結果画面からロビーへの復帰はドライバが行う。

```sh
mise run playtest:studio -- start <edit-id> tandem-rails 4
mise run playtest -- studio-agent tandem-rails <run> --variant Hybrid --trial 10 --preset local-hierarchical --clients <front-id> <rear-id> <cat-id> <spectator-id>
```

既定の猫は HybridCat で、ペルソナは `cat-regular`。
`--opponent Attacker|Chaser|Director|HybridCat` と `--cat-persona <id>` で変えられる。
結果は `captures/playtest/tandem-rails/<run>/agent/<trial-id>/` に通常の agent と同じ形式で保存される。
この経路は開発用で、実際のネットワーク遅延や人間の画面認識を測るものではない。

## 猫と交代制

`J` で乗員、`C` で猫に参加。空いた乗員席は BOT が担当する。猫がいなければ通常試合は CPU 戦になる。
ロビーで `N` は猫の種類、`T` は交代制、`1`〜`5` は Classic、Routes、Purpose、Difficulty、Hybrid の開始。
交代制では結果画面にその試合の役割を残し、次の試合で前席→後席→猫→前席と交代する。観戦者は交代しない。

猫は `A` / `D` で移動する。Attacker は `Q` タックルと `E` パンチ、Chaser は `Space` で同じレーンに突進、
Director は `F` で現在のレーンに罠を置く。HybridCat は全能力を使える。
突進と罠はレーン移動で避ける。Chaser は距離を詰める物理追跡ではなくレーン予測の試作。

## ローカルモデルで別条件を試す

[対戦比較の条件と結果](../reports/course-comparison.md)を参照。別条件を測る場合は新しい出力先を指定する。既存の観戦用記録は上書きしない。

```sh
mise exec -- python games/tandem-rails/playtest/llm_match.py --mode Hybrid --evidence-dir captures/playtest/tandem-rails/new-g8-run
mise exec -- lune run games/tandem-rails/playtest/verify_agent_match.luau
mise exec -- lune run games/tandem-rails/playtest/livemock.luau
```
