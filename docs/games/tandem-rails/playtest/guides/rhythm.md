# G-1・G-2 のプレイテスト

[操作と判定](../../design/concepts/g-rhythm-action/prototype.md) · [実行経路](../../architecture/playtest-execution.md) · [プレイテスト一覧](../README.md)

2人が同じ音を聞き、同じ画面を見て遊ぶための比較試作。G-1 は上下の独立した譜面、G-2 は上段が方向を維持・切替し、下段が打撃を重ねる。両方とも上段が `Front`、下段が `Rear`。猫は参加しない。

## 試したいことから選ぶ

| 目的 | 入口 | 分かること |
|---|---|---|
| すぐに2人で遊ぶ | Studio で Play し、6 または 7 | パッド2台での遊び心地。自動保存はしない |
| G-2 の3D画面を見る | Studio で Play し、8 | [並列の二人と3レーン](../reports/g2-framing.md)。自分の外観で判定線と次の入力が見えるか確認する |
| 2人の実入力を収録する | [パッド2台用設定](../../../../../games/tandem-rails/playtest/rhythm-pads.json) | パッドの補正済みの操作と席別の判定 |
| 1人で AI と組む | [人間と AI の設定](../../../../../games/tandem-rails/playtest/rhythm-studio.json) | 上段の Gamepad1 が人間、下段が AI |
| 判定や再生を素早く調べる | Lune の `g1-smoke`、`g2-smoke` | 固定入力方針の到達点と記録。音声出力はない |
| ペルソナの差を調べる | Lune の `g1-local`、`g2-local` | 役ごとの方針、模擬操作、判定、評価 |
| 実際の音楽時計で AI を動かす | Studio の `studio-agent` | 表示フレームでの操作、同期判定、音の予約状況 |

## G-2 の3Dプレビューを開く

1. Studio の Play でコース選択画面を開く。観戦席のまま **8** または「G-2 3Dプレビュー」を押す。ゲームパッドは不要。
2. 左下の P1 が「本人」に変わったら、白い判定線の上に、右のオレンジの帯、左への切替、中央の菱形が見えるか確かめる。「仮人形」なら本人の外観を取得できていない。P2 は AI 席の見本。
3. 座席は並列で固定。左席の P1 は左右のレーン、右席の P2 は中央を担当する。**Backspace** または「戻る」でコース選択に戻る。

この画面は33小節目の52.2秒に固定され、音・採点・入力記録は開始しない。**6** と **7** は引き続き上下二段の表示で一曲を演奏する。

## まず Lune で確認する

以下はリポジトリ直下で実行する。出力は `captures/playtest/tandem-rails/<試行名>/` に保存される。再試行するときは毎回別の名前を使う。

```sh
mise run playtest -- doctor tandem-rails
mise run playtest -- flow tandem-rails check-g2 --flow g2-smoke
mise run playtest -- flow tandem-rails check-g1 --flow g1-smoke
```

AI の例では、ローカルの `llama-server` を `127.0.0.1:18087`、モデル別名 `local` で起動しておく。階層型は既定で `build/deciders/d3-lite` も使う。用意するモデルと起動引数は [Agentic Playtest](../../../../../.apm/skills/agentic-playtest/SKILL.md) を参照。

```sh
mise run playtest -- flow tandem-rails agents-g2 --flow g2-local
mise run playtest -- flow tandem-rails agents-g1 --flow g1-local
uv run games/tandem-rails/playtest/compare_rhythm.py agents-g1 agents-g2
```

両フローは `--trial 10` 相当で、上段が `novice-child`、下段が `regular-adult`。担当を入れ替えるときは次のように `--trial 55` を使う。試行番号は [設定](../../../../../games/tandem-rails/playtest/config.json) のペルソナ順と時刻補正の組み合わせで決まる。

```sh
mise run playtest -- agent tandem-rails reverse-g1 --variant G-1 --trial 55 --preset local-hierarchical
mise run playtest -- agent tandem-rails reverse-g2 --variant G-2 --trial 55 --preset local-hierarchical
uv run games/tandem-rails/playtest/compare_rhythm.py reverse-g1 reverse-g2
```

## Studio で収録する

1. `mise run studio:up tandem-rails` で最新のビルドを開く。自動起動用の Workspace 属性 `RhythmTrial` は外す。
2. 1台で Play を開始し、選択画面で待つ。`mise run playtest:studio -- list` で対象の ID を確認する。
3. 目的に応じて次のうち1つを実行する。`STUDIO_ID` をその ID に置き換える。自分で 6 や 7 は押さない。別のサーバー ID や観戦専用の窓は不要。

```sh
mise run playtest -- session tandem-rails pads-g2 --variant G-2 --trial 10 --session games/tandem-rails/playtest/rhythm-pads.json --clients STUDIO_ID
mise run playtest -- session tandem-rails partner-g2 --variant G-2 --trial 10 --session games/tandem-rails/playtest/rhythm-studio.json --clients STUDIO_ID --wait-for-pad
mise run playtest -- studio-agent tandem-rails studio-g2 --variant G-2 --trial 10 --preset local-hierarchical --clients STUDIO_ID
```

人間と AI の例では、画面に「準備できたらスタート」と出たら、ゲーム画面を一度クリックし、上段の人がパッドの **×（DualShock 4）または A（Xbox）を押して離す**。8拍の予備拍が始まる。最初の L は十字キーの左を構えてから、白線に合わせて同じボタンを押す。R は右を構える。チャットや Roblox メニューを操作している間は入力を受け付けない。

`--wait-for-pad` は人間席を含む Studio のリズム試行で使える。両席が人間なら上段、下段だけが人間なら下段のパッドで開始する。音を事前ロードして待ち、開始操作は演奏記録に含めない。この指定を省くと準備が済み次第、予備拍が始まる。

G-1 では `--variant G-1` と新しい試行名を使う。曲の終了後、結果を3秒間表示してから記録が書き出される。待機中や演奏中に Backspace を押すと中断になり、完走結果は保存されない。パッドを2台接続した場合、担当を交換するときは持ち替える。各パッドの補正は機器に合わせておく。

## AI が決めること

8小節ごとに7回、各席が `Steady`（通常ノーツも打つ）、`Link`（金色の協力ノーツを優先）、`Wait`（新たな打撃を控える）から選ぶ。選んだ方針は、モーターがこれから見つける記号に効く。すでに予約した動作や長押しの解除は残る。曲頭は `Steady` で予備拍中に見えた記号を準備する。

モデルに渡すのは得点、経過時間、ゲージ、連携数、自席の表示記号と位置、相手側の金色の記号数。モーターは見えている位置と移動速度から押す時刻を見積もる。反応時間に応じた揺らぎと見送りは仮定値。モデルは音や画素を認識していない。毎打の成否はモデルの反射神経を表さない。

- Lune は120 Hzで判定を進める。階層型の実時間設定では方針決定に期限がある。停止時計の `local-direct` も選べる。
- Studio は音声ミキサーの時計で進み、同じクライアントで両席を処理する。CPU は `{"controller":"cpu","host":"studio-client"}`、固定 BOT は `{"controller":"fixed-policy"}` と指定する。この試作では両方とも同じ基準モーターで、反応のばらつきがない。
- 経験は席別に `none`、`session`、`persistent`、`fork` から選べる。保存場所は `captures/playtest/tandem-rails/profiles/rhythm/<profile>/<席>.json`。通常対戦の記憶から分けている。`fork` は元の経験を書き換えない。再挑戦を選んだ場合、2曲目は試行の `experience/round-2/` に出力される。

## 入力を再生する

AI 席があるときは `agent/<試行ID>/`、それ以外では `session/<試行ID>/` に結果がある。`inputs.json` は `input-recording` を指定したときの受理記録。曲頭の3.2秒前の予備拍開始が `at = 0` で、単位は秒。判定前のパッド補正を反映し、ボタンの押下と解放を分けて記録する。方針選択ログの `view.elapsed` は曲頭が0秒。

次の例を `build/rhythm-replay.json` として保存する。`recording` には実際の出力先を指定する。

```json
{
  "runtime": "lune",
  "clock": "fixed",
  "seats": {
    "Front": {"controller": "recorded"},
    "Rear": {"controller": "recorded"}
  },
  "recording": "captures/playtest/tandem-rails/agents-g2/agent/novice-child-regular-adult-10/inputs.json",
  "observers": ["input-recording", "metrics"]
}
```

```sh
mise run playtest -- session tandem-rails review-g2 --variant G-2 --trial 10 --session build/rhythm-replay.json
uv run games/tandem-rails/playtest/compare_rhythm.py --replay agents-g2 review-g2
```

`--replay` には元の試行、両席を再生した試行の順で名前を渡す。入力数、席・時刻・操作・順序、全ゲーム指標を照合する。食い違いがあれば最初に違った入力番号や指標名を表示して失敗する。両試行で `input-recording` が必要。音声予約は Studio 固有なので、別途 `audioDeferred` と `dropped` を確認する。

どちらかを別の操作者に替えれば残りの席だけ再生できる。このときは結果が変わるため、全席の一致を調べる `--replay` は使わない。Studio で再生する場合は `runtime` を `studio`、`clock` を `realtime` に変更して `--clients STUDIO_ID` を追加する。

## 結果の読み方

- `clear` は最後まで曲が進んだことを示す。両席とも全ミスでも曲は終わる。方式の違いは得点率、席別の PERFECT・GREAT・GOOD・MISS、長押し完遂率、協力判定の種類ごとの成立数で読む。
- 同期失敗は、一方以上の指定入力が成立しない場合、両者が入力したが GREAT 未満の判定を含む場合、残りのうち打点差が40 msを超えた場合の順に分ける。平均打点差の分母は双方の打点がある組だけ。
- 入力密度は演奏中の押下と解放を方向切替も含めて数えた値。最長無入力時間には曲頭と曲末の空白も入る。長押しを続けている時間も含むため、待たされた時間と解釈しない。
- 比較コマンドには新規経験で始めた AI 試行を1つずつ渡す。席、ペルソナ、モード以外の条件、コード、モデルが一致することを確かめ、判断期限切れや音の予約失敗がある試行は除外する。別の試行名で同一設定を繰り返しても、モデルの選択と実際のフレーム時間は変動する。
- `Front.jsonl` と `Rear.jsonl` はそれぞれ AI が担当した場合の方針履歴。`assessment.md` は AI による振り返り。面白さ、二人の一体感、聴き取りやすさは人間のペアに確かめる。
