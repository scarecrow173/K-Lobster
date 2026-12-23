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

## ローカルモデルによる対戦比較

Qwen3-4B-Q4_K_M の構造化観測で各条件を1回ずつ実行した。CPU 列は乗員2席、他は猫を含む3席をモデルが担当。
値は乗員の得点で、○は完走、×は途中敗退。空欄は未測定。下の固定操作108試行とは別の実験である。

| コース | CPU | Attacker | Chaser | Director | HybridCat |
|---|---:|---:|---:|---:|---:|
| Classic | ×900 | | | | ×1300 |
| Routes | ×1500 | | | | ○6250 |
| Purpose | ×1200 | | | | ×2200 |
| Difficulty | ×1900 | | | | ○2450 |
| Hybrid | ×1200 | ○3000 | ○3050 | ×1700 | ○2850 |

Hybrid の Chaser は猫が25回すべて待機した。高得点から突進が弱いとは判断できない。
HybridCat は罠8回で乗員がライフ1を残した。この試合の56入力を観戦用に同梱した。
比較は同一モデルの小規模な試行で、勝率や人間の好みは測っていない。
別条件を測る場合は新しい出力先を指定する。既存の観戦用記録は上書きしない。

```sh
mise exec -- python games/tandem-rails/playtest/llm_match.py --mode Hybrid --evidence-dir captures/playtest/tandem-rails/new-g8-run
mise exec -- lune run games/tandem-rails/playtest/verify_agent_match.luau
mise exec -- lune run games/tandem-rails/playtest/livemock.luau
```

## 固定操作による5モード比較

2026-12-19 / Tandem Rails / 測定のみ・Studio 不使用

## 目的

5つのゲームモード（Classic・Routes・Purpose・Difficulty・Hybrid）を、同一条件の CPU リプレイで
測定し、完走率・被弾・得点・進路選択の構造を比較する。固定作戦のリプレイを基準として含め、
適応ポリシーの得失を切り分ける。

## 方法

- 測定はすべて Lune の決定的リプレイ（`games/tandem-rails/playtest/replay.luau` + `policy.luau` の
  ルールベース CPU ポリシー）。Studio、LLM エージェント、画像経路は使っていない。
  推論サーバを立てないためポートは未使用（既定の 18087 には触れていない）。
- 試行計画は既存の `scripts/playtest.py` の `plan()` をそのまま使用。
  6ペルソナの全36組 × 反応時間オフセット3条件（-0.05, 0, +0.05）= 各モード108試行。
  モード間で試行計画は完全一致（対応のある測定）。
- ゲームロジックは HEAD（`2e6791a`）から git 無視済みの `build/tandem-course-comparison/baseline/` に
  書き出した固定コピーで実行。各実行フォルダの `manifest.json` に固定コピーの SHA-256 を記録済み。
  実際、測定の途中で作業ツリーの `Round.luau` と `GameConfig.luau` が並行作業により HEAD から
  書き換わったが、固定コピーは HEAD と一致したままで、結果に混入していないことをハッシュで確認した。
- 検証は既存の `compare.py` の `summarize()`（得点・ライフ・コンボの内整合性を全試行で検査）と
  `courses.py` の `check_courses()`（選択のロック・後席投票・レベル遷移の整合性を検査）を通した。
  いずれも全16実行で違反なし。
- 実行名は `g1cmp-<ラベル>`。結果は `captures/playtest/tandem-rails/g1cmp-*/`、
  集計は `build/tandem-course-comparison/evaluation.json`。
- 再現性の照合: 既存の `course-abc-v1`（12構成）、`course-classic-regression`、`course-routes-regression`
  と重複する構成の数値が完走数・平均点・被弾・回復ですべて完全一致した。同一ロジックでの決定的再現を確認済み。

## 結果：適応ポリシー（5モード、各108試行）

| モード | 完走 | 平均点 | うちボーナス外 | 被弾 | 回復 | 危険数 | 被弾率 |
|---|---:|---:|---:|---:|---:|---:|---:|
| [Classic](../../../../../captures/playtest/tandem-rails/g1cmp-Classic/feedback.md) | 103/108 | 2555 | 2555 | 25 | 0 | 3789 | 0.7% |
| [Routes](../../../../../captures/playtest/tandem-rails/g1cmp-Routes/feedback.md) | 108/108 | 5641 | 4207 | 173 | 147 | 4964 | 3.5% |
| [Purpose](../../../../../captures/playtest/tandem-rails/g1cmp-Purpose/feedback.md) | 93/108 | 5464 | 4465 | 105 | 22 | 3546 | 3.0% |
| [Difficulty](../../../../../captures/playtest/tandem-rails/g1cmp-Difficulty/feedback.md) | 105/108 | 5549 | 4460 | 36 | 7 | 3701 | 1.0% |
| [Hybrid](../../../../../captures/playtest/tandem-rails/g1cmp-Hybrid/feedback.md) | 105/108 | 5744 | 4655 | 36 | 15 | 3701 | 1.0% |

被弾の内訳（測定値）:

- 全モードで猫の攻撃による被弾は0件。被弾はすべてレーン行（Rows）と、Routes の復帰判定に集中する。
- Routes の被弾173件のうち復帰判定が137件（復帰機会1076回中12.7%）、レーン行は36件。
- Classic・Purpose には回復手段がなく、被弾がそのままライフを削る。

進路選択（コースモード、測定値）:

| モード | 挑戦 / 維持 / 立て直し | 後席の希望と一致 |
|---|---|---|
| Purpose | 161 / 137 / 11 | 261/309 (84%) |
| Difficulty | 161 / 152 / 8 | 268/321 (84%) |
| Hybrid | 161 / 152 / 8 | 268/321 (84%) |

Difficulty と Hybrid は選択列・被弾が一致し、報酬レベルの扱いだけが違う
（Hybrid は Purpose 式の報酬で平均点と回復が増える）。不一致の選択数の差は
早期失敗で決定機会そのものが減るため。

## 結果：固定作戦ベースライン（各108試行、前席の決定だけを固定）

| 実行 | 完走 | 平均点 | 被弾 | 回復 | 希望一致 |
|---|---:|---:|---:|---:|---|
| [Purpose-fixed-Risk](../../../../../captures/playtest/tandem-rails/g1cmp-Purpose-fixed-Risk/feedback.md) | 84/108 | 7405 | 120 | 0 | 151/290 |
| [Purpose-fixed-Steady](../../../../../captures/playtest/tandem-rails/g1cmp-Purpose-fixed-Steady/feedback.md) | 106/108 | 3290 | 12 | 0 | 53/321 |
| [Purpose-fixed-Recover](../../../../../captures/playtest/tandem-rails/g1cmp-Purpose-fixed-Recover/feedback.md) | 108/108 | 1947 | 2 | 2 | 1/324 |
| [Difficulty-fixed-Risk](../../../../../captures/playtest/tandem-rails/g1cmp-Difficulty-fixed-Risk/feedback.md) | 84/108 | 6806 | 120 | 0 | 155/304 |
| [Difficulty-fixed-Steady](../../../../../captures/playtest/tandem-rails/g1cmp-Difficulty-fixed-Steady/feedback.md) | 106/108 | 3290 | 12 | 0 | 53/321 |
| [Difficulty-fixed-Recover](../../../../../captures/playtest/tandem-rails/g1cmp-Difficulty-fixed-Recover/feedback.md) | 108/108 | 2244 | 4 | 4 | 2/324 |
| [Hybrid-fixed-Risk](../../../../../captures/playtest/tandem-rails/g1cmp-Hybrid-fixed-Risk/feedback.md) | 84/108 | 7472 | 120 | 0 | 155/304 |
| [Hybrid-fixed-Steady](../../../../../captures/playtest/tandem-rails/g1cmp-Hybrid-fixed-Steady/feedback.md) | 106/108 | 3290 | 12 | 0 | 53/321 |
| [Hybrid-fixed-Recover](../../../../../captures/playtest/tandem-rails/g1cmp-Hybrid-fixed-Recover/feedback.md) | 108/108 | 2145 | 4 | 4 | 2/324 |
| [Routes-fixed-safe](../../../../../captures/playtest/tandem-rails/g1cmp-Routes-fixed-safe/feedback.md) | 105/108 | 3752 | 15 | 0 | — |
| [Routes-fixed-bonus](../../../../../captures/playtest/tandem-rails/g1cmp-Routes-fixed-bonus/feedback.md) | 80/108 | 5392 | 148 | 0 | — |

固定 Steady は3モードで完全に同じ結果（常にレベル3のまま推移するため行構成が一致する）。
固定作戦では回復がほぼ発生しない（Recover 固定のみ低レベル維持でわずかに発生）。

## 結果：ペルソナ別（適応ポリシー、役割 pooled・各36試行）

| モード | ペルソナ | 完走 | 被弾 | 平均点 |
|---|---|---:|---:|---:|
| Classic | novice 系 | 31/36 | 25 | 2360-2371 |
| Classic | regular・expert 系 | 36/36 | 0 | 2650 |
| Routes | novice 系 | 36/36 | 124-128 | 4486-4535 |
| Routes | regular 系 | 36/36 | 32-42 | 5974-5978 |
| Routes | expert 系 | 36/36 | 10 | 6436 |
| Purpose | novice 系 | 24/36 | 77-85 | 3488-3682 |
| Purpose | regular 系 | 32-34/36 | 16-26 | 4939-6569 |
| Purpose | expert 系 | 36/36 | 3 | 7054 |
| Difficulty | novice 系 | 32-34/36 | 31-35 | 4388-4451 |
| Difficulty | regular 系 | 36/36 | 3 | 5001-6451 |
| Difficulty | expert 系 | 36/36 | 0 | 6500 |
| Hybrid | novice 系 | 32-34/36 | 31-35 | 4447-4497 |
| Hybrid | regular 系 | 36/36 | 3 | 5010-6810 |
| Hybrid | expert 系 | 36/36 | 0 | 6850 |

（novice 系 = novice-child / novice-adult、反応0.52-0.58秒・合図0.55-0.62秒。
regular 系 = 0.36-0.40秒、expert 系 = 0.22-0.26秒。詳細は各 `games/tandem-rails/playtest/<persona>.json`。）

## 所見（ログに基づく解釈。測定値そのものではない）

1. **猫の攻撃は全モードでCPUポリシーに一度も命中しなかった。** テレグラフ1.8秒に対し最遅ペルソナでも
   合図+反応が間に合う。モード間の差はすべてレーン行と復帰判定から出る。攻撃側の難度は
   このポリシーでは弁別力を持たない。
2. **Routes は完走率に技能差が出ない。** novice 系でも36/36が完走するが、被弾は expert の10件に対し
   124-128件。回復レーンがミスを吸収する構造で、完走率の代わりに被弾数が技能の指標になる。
   その代わり復帰判定の失敗（137件）が被弾の主因で、ボーナス狙いの往復がリスク源として機能している。
3. **Purpose は novice の完走を大きく削る（24/36）。** Difficulty/Hybrid では同じ選択傾向でも
   32-34/36まで改善する。Purpose は Risk 選択で即レベル5（予告1.35秒）に跳ぶのに対し、
   Difficulty 系は段階上昇のため途中にレベル3-4の区間を挟む。この差が予告時間の短い区間での
   反応遅れを直接失敗に結びつけていると読める。因果の特定ではなく、レベル設計と整合する仮説。
4. **適応ポリシーは Routes では両固定作戦を完走・得点の両方で上回る。** コースモードでは
   固定 Steady/Recover の完走率にわずかに及ばない代わりに得点を大きく上回る。
   固定 Risk は最高得点だが完走は84/108で、適応は Difficulty/Hybrid で+21試行、Purpose で+9試行多い。
5. **後席の希望一致は適応で84%、固定作戦では最大でも52%（固定 Recover では0.3%）。**
   固定作戦は後席の希望を事実上無視するため、VISION の「相棒の合図で動く」体験には
   適応的な選択が必要という測定上の裏付けになる。
6. **得点のモード間比較は構造差を含む。** 行の総数・コイン配置・ボーナス機会がモードごとに違うため、
   平均点の大小はモードの出来ではなくスコア機会の設計差を反映する。完走率と被弾率は
   モード間で同じ意味を持つが、得点は同一モード内か固定作戦との対比でのみ使うべき。

## 出典の区別と限界

- **測定値**: 本実行 `g1cmp-*`（2026-12-19、HEAD `2e6791a` の固定コピー）。表の数値はすべて
  `captures/playtest/tandem-rails/g1cmp-*/` の試行 JSON から集計し、内整合性を機械検証済み。
- **再現性の照合**: 既存の `course-abc-v1`・`course-classic-regression`・`course-routes-regression`
  との完全一致を確認したものの、それらは別時点の測定であり、本表には既存実行の数値を混ぜていない。
- **自動所見**: 各実行の `feedback.md` はログからの自動生成（計16実行×216件）。
  **Worker や人間の感想は0件。本書の所見は測定値の解釈であり、プレイヤーの声ではない。**
- **限界**: CPU ポリシーは固定ルールで、人間の判断・疲労・学習を再現しない。
  人間への外挿の根拠はない（[agentic-playtest-v1](../../../../platform/playtest/reports/agentic-playtest-v1.md) の方針に同じ）。
  反応時間はペルソナ3値+オフセットのみで、分布の分散は測っていない。乱数要素はなく
  同一条件は完全に決定的で、再測定は同じ値を返す。
