# G-1・G-2 のプレイテスト

シーソーやバネで跳ぶ新モードは [G-1X・G-2X の遊び方](action-rides.md)へ。

[操作と判定](../../design/concepts/g-rhythm-action/prototype.md) · [実行経路](../../architecture/playtest-execution.md) · [プレイテスト一覧](../README.md)

G-1 は二台で並走し、左の P1（`Front`）は赤い丸、右の P2（`Rear`）は青いひし形を打つ。G-2 は一台に乗り、P1 が方向、P2 が打撃を担当する。どちらも一つの画面と時計を共有する。リズム試作の猫は演出のみ。

## 頂上からの急降下を試す

[両モードの同じ瞬間の画面と計測結果](../reports/crest-and-drop.md)

**G** で G-1、**9** で G-2 の3Dを選ぶと、[カメラ④と頂上の1拍](../../architecture/speed-and-3d-course.md#頂上の1拍を試す)を試せる。進路は「本線のみ」でよい。曲の開始から27.68秒で「急降下　あと 1 拍」が出る。予備拍の3.2秒は含めない。

1. 上りの終わりに、次のカーブの灯りが見えるか。風が引いても、次に打つ拍を見失わないか。
2. 16小節目の最後は二人で打つ。続く17小節目の頭で、G-1 の左はもう一度 **× / A**、G-2 の P1 はもう一度 **右**。同じレーンの二打を区別できるか。
3. 低音が戻ったとき、車両が先に落ちて体が浮くように感じるか。画角が広がっても白線と相棒の一打を追えるか。

「黒ひげの大追跡」を選ぶと、同じ試行で57.60秒にも短い溜めからの落下を試せる。共通曲は打点が異なるので、画面の指示に従う。

## 試したいことから選ぶ

| 目的 | 入口 | 分かること |
|---|---|---|
| 寄り道を選ぶ | **0**、パッドの **R1**、画面左下の進路ボタン | 標準 → 黒ひげの大追跡 → 食器棚 → おまかせ → 本線のみ。選んでから G・9・6・7 で出発 |
| G-1 を3Dで遊ぶ | **G**、パッドの **□ / X** | パッド1台なら CPU と、2台なら二人で別々の車両に乗る。自動保存はしない |
| G-2 を3Dで遊ぶ | **9**、パッドの **△ / Y** | パッド1台なら CPU と、2台なら二人で一台に乗る。自動保存はしない |
| 上下二段で比べる | **6** で G-1、**7** で G-2 | パッド2台で同じ表示方式を試す |
| G-2 の構図を止めて見る | Studio で Play し、8 | [並列の二人と3レーン](../reports/g2-framing.md)。自分の外観で判定線と次の入力が見えるか確認する |
| 2人の実入力を収録する | [パッド2台用設定](../../../../../games/tandem-rails/playtest/rhythm-pads.json) | パッドの補正済みの操作と席別の判定 |
| 1人で AI と組む | [人間と AI の設定](../../../../../games/tandem-rails/playtest/rhythm-studio.json) | P1 の Gamepad1 が人間、P2 が AI |
| 判定や再生を素早く調べる | Lune の `g1-smoke`、`g2-smoke` | 固定入力方針の到達点と記録。音声出力はない |
| ペルソナの差を調べる | Lune の `g1-local`、`g2-local` | 役ごとの方針、模擬操作、判定、評価 |
| 実際の音楽時計で AI を動かす | Studio の `studio-agent` | 表示フレームでの操作、同期判定、音の予約状況 |

## G-1 の3Dで一曲遊ぶ

[専用譜面と曲別の音](../reports/g1-spool.md) · [二台が並走する画面と検証結果](../reports/g1-ride.md) · [独立機体型で試したいこと](../../design/concepts/g-rhythm-action/g1-independent.md)

1. 初回と Studio の更新後は[ローカル音源を配置する](../../../../../games/tandem-rails/audio/greybox/interactive/README.md#studio-のローカル音源を準備する)。パッドをつないで Play を開始する。二人で遊ぶときは選択前に2台ともつなぐ。
2. コース選択で **G**、DualShock 4 の **□**、Xbox の **X**、または画面下の「G-1 3D」を選ぶ。標準は「糸巻きリレー」。進路を変えるには、先に **0 / R1** を押す。
3. 開始案内が出たらゲーム画面にフォーカスを移す。P1 が **× / A を押して離す** と予備拍が8拍鳴る。以降も両者とも **× / A** を使う。白線に自分のノーツが来たら1回ずつ押す。
4. 左は P1 の赤い丸、右は P2 の青いひし形。打った車両の耳とランプが光り、判定は各自の白線の下に出る。**Backspace** または「戻る」で途中終了できる。

| 見えるもの | 何をするか |
|---|---|
| 左右が交互に流れる | 相手の音の隙間に自分の音を入れる。自分の側の形だけを追う |
| ノーツ脇の金の粒 | 受け渡しの区間。成功した一打から相棒の次の打点へ光が飛ぶ。光が届かなくても自分のノーツは打てる |
| 紫の鎖 | 二人で同時に打つ。成功すると二台の間が光り、画面上部に SYNC が出る |
| 金の太陽 | 共鳴が満タンなら二人の一打で BURST を狙う |

最初の3小節で自分の打音を覚える。4小節目の3拍目で一緒に打ち、5小節目から相棒へ渡す。上りで半拍ずつ交代して、頂点の手前で一度間を空ける。**16、32、44、56小節目**でバーストを狙う。最後は3拍目でそろえて余韻を聞く。寄り道を選ぶと、本線32小節目の後に別の曲が32小節入り、復帰後のバーストは通算76、88小節目になる。

## G-2 の3Dで一曲遊ぶ

[木の門、上り、頂上、急降下、谷底を画面で見る](../reports/g2-coaster.md#猫の足音を走る) · [以前のコースと比較する](../reports/g2-paws.md#何を見てほしいか)

初回と Studio の更新後は、Play を始める前に[ローカル音源を配置する](../../../../../games/tandem-rails/audio/greybox/interactive/README.md#studio-のローカル音源を準備する)。**9** では「猫の足音」と曲専用の譜面を使う。音源が不足すると Output に対象が出て、演奏を開始せずに選択画面に戻る。

1. パッドを接続して Studio で Play を開始する。コース選択画面で進路を選び、**9** または「G-2 3D」を選ぶ。パッド2台で試すときは選ぶ前に両方をつなぐ。
2. P1 は左席の「本人」。外観を取得できなければ「仮人形」と表示する。右席はパッド1台なら「CPU」、2台なら「ゲスト」。AI との収録は[別の入口](#studio-で収録する)を使う。
3. 開始案内が出たらゲーム画面を一度クリックし、P1 が **×（DualShock 4）または A（Xbox）を押して離す**。8拍の予備拍が始まる。最初のオレンジの矢印が白線に来た瞬間に、**十字キーの左だけ**を押す。予備拍の間は左を押さずに待つ。
4. 本線は56小節、寄り道は88小節でゴール。結果は約9秒間表示される。途中で戻るには **Backspace** または「戻る」を使う。

| 目印 | 操作と手応え |
|---|---|
| 外側のオレンジの矢印 | P1 が十字キーの左か右を単独で押す。左右は画面を見た向き |
| 中央の水色のひし形 | P2 がボタンを押す。中央のランプが弾む |
| 長い帯と二重矢印 | P1 は方向を、P2 はボタンを押し続ける。二重矢印で P1 は逆方向に切り替える |
| 帯の切れ目と輪付きの矢印 | 切れ目で保持中のキーを離す。次の輪で同じ方向を改めて押す |
| 紫の鎖 | つながった二つの入力をそろえる。追加ボタンは不要。成立すると車両の両側に波が広がる |
| 矢印のない丸印 | P1 が **× / A だけ**を押す。ゲージが満ちたら金色でつながった組を二人で決める |

**9・10小節目**は、保持中の耳やランプに返る相棒の色を見る。**13小節目**は、巻き上げ機の刻みを聞きながら窓の前で曲がる線路を探す。**15〜16小節目**は灯柱が高くなり、レール脇の小灯が次のテンポを刻む。**17小節目**で坂を越えたら、風の音が増し、下に見えたカーブに続く。予告の文字を見なくても、次の速さに備えられるか試す。**本線の33小節目**（寄り道ありなら通算65小節目）は、左右の切替と解除を挟む押し直しの違いを見る。

## 個人の判定と二人の同期を読む

白線のすぐ下に、打った位置ごとの判定が最長約0.46秒出る。G-1 は各自の線路、G-2 の P1 は左右、P2 は中央を見る。

**PERFECT** は打点との差が30 ms以内、30 msを超えて65 ms以内なら **GREAT**、65 msを超えて100 ms以内なら **GOOD**。判定外や保持の失敗は **MISS** になる。G-2 の長押しは最初に成功しても途中で途切れると開始分を失う。G-2 の保持・切替・解除は左右の席の欄に出る。

二人で打つときは、上中央で同期の成否を確認する。各自に判定が出ても、二人の打点が離れると同期に失敗する。終了後は個人別の成功率と4段階の件数が並ぶ。

## 曲を指定する

**まず標準のまま G か 9 で走り、次に 0 を1回押して同じモードで出発する。** 最初の32小節は同じ。本線の29小節目から左上に次の行き先と残り拍数が出る。大追跡では猫が近づく上りに備える。食器棚では減速後に続くカーブで、G-1 は受け渡し、G-2 はホールドと離し直しを試す。

| メニュー | CLIの進路 | 本編の長さ | 合流 |
|---|---|---:|---|
| 本線のみ | `--rhythm-route continue` | 89.60秒 | そのまま続行 |
| 黒ひげの大追跡 | `--rhythm-route boss` | 134.40秒 | 96.00秒 |
| 食器棚 | `--rhythm-route cupboard` | 145.92秒 | 107.52秒 |
| おまかせ | `--rhythm-route shuffle` | 上の3通り | 出発前に決定 |

標準の **6・7** は固定テンポの練習、**G** は「糸巻きリレー」、**9** は「猫の足音」の本線。ほかの進路を選ぶと **6** で「糸巻きリレー」、**7・9** で「猫の足音」が始まる。**8** の静止プレビューと CLI にはメニューでの選択が影響しない。予備拍は表の時間に含まない。走り始めてから進路は変更できない。

可変テンポを試すときは、`session` または `studio-agent` で曲を指定する。`flow` は決められた条件のまま実行する。Lune も Studio と同じ秒数・拍・操作譜面を使う。Lune では WAV の配置は不要。

| 追加する引数 | 使える方式 | 試せること |
|---|---|---|
| `--rhythm-song g2` | G-2 | **9** と同じ「猫の足音」の専用譜面 |
| `--rhythm-song g1` | G-1 | 「糸巻きリレー」で左右の受け渡しを演奏。2D では上下二段で表示 |
| `--rhythm-song common` | 両方 | 「工作台の冒険」で曲をそろえて操作を比較 |
| 指定なし | 両方 | 以前の記録と照合できる150 BPMの練習譜面 |

進路、シード、編成は選曲時だけ指定できる。曲だけを指定すると本線のまま、編成は成績に合わせて変わる。`--rhythm-mix full` で全編成に固定する。通常の `adaptive` では4小節ごとに獲得率が85%以上で一段増え、60%未満で一段減る。上限は3パート、下限は1パート。3Dでは左上の棒、2Dでは MIX に反映される。

同じ進路と配置で二方式を比べるには、同じ共通曲と `--rhythm-seed`（1〜2147483646）を使う。シード1の抽選は大追跡、3は食器棚。特定の道で配置だけ変えるなら進路名とシードの両方を指定する。

```sh
mise run playtest -- session tandem-rails compare-tea-g1 --variant G-1 --trial 10 --rhythm-song common --rhythm-route shuffle --rhythm-seed 3 --session games/tandem-rails/playtest/rhythm-fixed.json
mise run playtest -- session tandem-rails compare-tea-g2 --variant G-2 --trial 10 --rhythm-song common --rhythm-route shuffle --rhythm-seed 3 --session games/tandem-rails/playtest/rhythm-fixed.json
```

入力を再生するときも同じ選曲を指定する。`inputs.json` の `context.song` と一致しない場合は、再生前に停止する。`context.song` がない記録は選曲なしで再生する。G-2 の新しい記録には `context.steering` が `dpad` として残る。これがない記録で P1 を再生すると、その試遊当時の方向とボタンを組み合わせる判定が有効になる。P2 だけを再生して P1 を交代した場合は、新しい十字キー操作を使う。

## G-2 の3Dプレビューを開く

1. Studio の Play でコース選択画面を開く。観戦席のまま **8** または「3D 構図」を押す。ゲームパッドは不要。
2. 左下の P1 が「本人」に変わったら、白い判定線の上に、右のオレンジの帯、左への切替、中央の菱形が見えるか確かめる。「仮人形」なら本人の外観を取得できていない。P2 は AI 席の見本。
3. 座席は並列で固定。左席の P1 は左右のレーン、右席の P2 は中央を担当する。**Backspace** または「戻る」でコース選択に戻る。

この画面は33小節目の52.2秒に固定され、音・採点・入力記録は開始しない。**6** と **7** は引き続き上下二段の表示で一曲を演奏する。

## まず Lune で確認する

以下はリポジトリ直下で実行する。出力は `captures/playtest/tandem-rails/<試行名>/` に保存される。再試行するときは毎回別の名前を使う。

```sh
mise run playtest -- doctor tandem-rails
mise run playtest -- flow tandem-rails check-g2 --flow g2-smoke
mise run playtest -- flow tandem-rails check-g1 --flow g1-smoke
mise run playtest -- session tandem-rails check-paws --variant G-2 --rhythm-song g2 --trial 10 --session games/tandem-rails/playtest/rhythm-fixed.json
mise run playtest -- session tandem-rails check-relay --variant G-1 --rhythm-song g1 --trial 10 --session games/tandem-rails/playtest/rhythm-fixed.json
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
3. 目的に応じて次のうち1つを実行する。`STUDIO_ID` をその ID に置き換える。選択画面ではキーを押さずに待つ。別のサーバー ID や観戦専用の窓は不要。

```sh
mise run playtest -- session tandem-rails pads-g2 --variant G-2 --trial 10 --session games/tandem-rails/playtest/rhythm-pads.json --clients STUDIO_ID
mise run playtest -- session tandem-rails partner-g1 --variant G-1 --rhythm-song g1 --trial 10 --session games/tandem-rails/playtest/rhythm-studio.json --clients STUDIO_ID --wait-for-pad
mise run playtest -- session tandem-rails partner-g2 --variant G-2 --rhythm-song g2 --trial 10 --session games/tandem-rails/playtest/rhythm-studio.json --clients STUDIO_ID --wait-for-pad
mise run playtest -- studio-agent tandem-rails studio-g2 --variant G-2 --trial 10 --preset local-hierarchical --clients STUDIO_ID
```

Studio 収録では G-1 と G-2 ともに3Dで始まる。上下二段で比較するときは `--rhythm-view 2d` を追加する。Lune では表示方式を指定しない。

人間と AI の例では、P1 の開始案内が出たらゲーム画面にフォーカスを移し、手元の **× または A を押して離す**。P2 はローカル AI が操作する。チャットや Roblox メニューを操作している間は演奏の新しい入力を受け付けない。

`--wait-for-pad` は人間席を含む Studio のリズム試行で使える。両席が人間なら P1、P2 だけが人間なら P2 のパッドで開始する。音を事前ロードして待ち、開始操作は演奏記録に含めない。この指定を省くと準備が済み次第、予備拍が始まる。

G-1 の専用曲を収録するときは、試行名を変え、`--variant G-1 --rhythm-song g1` を指定する。同じ曲で両方式を比較する場合は双方で `--rhythm-song common` を使う。CLI 収録では両方式とも曲の終了後に結果を3秒間表示してから記録を書き出す。待機中や演奏中に Backspace を押すと中断になり、完走結果は保存されない。パッドを2台接続した場合、担当を交換するときは持ち替える。各パッドの補正は機器に合わせておく。

## AI が決めること

8小節ごとに、本線は7回、寄り道ありは11回、各席が `Steady`（通常ノーツも打つ）、`Link`（協力対象を優先）、`Wait`（新たな打撃を控える）から選ぶ。選んだ方針は、モーターがこれから見つける記号に効く。すでに予約した動作や長押しの解除は残る。曲頭は `Steady` で予備拍中に見えた記号を準備する。

モデルに渡すのは得点、経過時間、ゲージ、連携数、自席の表示記号と位置、相手側の協力対象の数。選曲時は本線と再生中の曲ID、現在の拍、BPM、パート数も渡す。未到達の曲順やシードは渡さない。モーターは見えている位置とテンポマップから押す時刻を見積もる。反応時間に応じた揺らぎと見送りは仮定値。モデルは音や画素を認識していない。毎打の成否はモデルの反射神経を表さない。

- Lune は120 Hzで判定を進める。階層型の実時間設定では方針決定に期限がある。停止時計の `local-direct` も選べる。
- Studio は音声ミキサーの時計で進み、同じクライアントで両席を処理する。CPU は `{"controller":"cpu","host":"studio-client"}`、固定 BOT は `{"controller":"fixed-policy"}` と指定する。この試作では両方とも同じ基準モーターで、反応のばらつきがない。
- 経験は席別に `none`、`session`、`persistent`、`fork` から選べる。保存場所は `captures/playtest/tandem-rails/profiles/rhythm/<profile>/<席>.json`。通常対戦の記憶から分けている。`fork` は元の経験を書き換えない。再挑戦を選んだ場合、2曲目は試行の `experience/round-2/` に出力される。

## 入力を再生する

AI 席があるときは `agent/<試行ID>/`、それ以外では `session/<試行ID>/` に結果がある。`inputs.json` は `input-recording` を指定したときの受理記録。曲頭の3.2秒前の予備拍開始が `at = 0` で、単位は秒。判定前のパッド補正を反映し、ボタンの押下と解放を分けて記録する。方針選択ログの `view.elapsed` は曲頭が0秒。

「糸巻きリレー」の新しい記録には `inputs.json` の `context.chart` と `result.json` の `chart` に `spool-v1` が入る。版のない旧記録を使うと、自動で以前の練習譜面を再現する。一席だけを再生する場合も両席が同じ旧譜面を使う。音は現行版で鳴る。専用譜面の点数と旧記録の点数は直接比べない。

選曲付きの試行は再生時にも同じ `--rhythm-song` を付ける。進路・シード・編成は省略すれば記録から復元し、上書きして元と食い違えば停止する。抽選は確定した進路を保存する。既定値の本線と可変編成は入力記録の該当キーを省略する。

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

### 同じ入力で表示を比べる

Studio の両席再生を、別の試行名で `--rhythm-view 2d` と `--rhythm-view 3d` の2回行う。上の `--replay` で両方の受理入力とゲーム指標を照合する。音の予約件数や表示条件は `result.json` で確認する。

- `dropped` は予約失敗と即時音の空き不足の合計。`audioDeferred` は衝撃点を次の刻みに移した件数。`effects` は個人音、保持、協力音の内訳。
- `route` と `courseLayout` は確定した進路と配置。`layout` は3Dの座席配置。G-1 は `TwinCarts`、G-2 は `SideBySide`。`legs` は各曲を通算何秒目から音源内のどこまで再生するかを記録する。`arrangement` には各4小節の入りで使う編成と、直前の4小節の得点・満点が残る。全席を再生して `--replay` で照合する。旧記録では残っている項目を比べる。
- `stems.cuts` は曲の切替直後0.25秒の観測。`overlap` は前曲の再生フラグが立っていた延べ回数。`outgoingOverrunMs` は前曲の再生位置が終了予定を超えた最大量。`incomingDuringFlagMs` はそのフラグが立っていた間の新曲の進み。フラグだけで音の重なりは判断できない。
- `stems` は曲の始終端各0.2秒を除き、描画フレームで音源の再生位置を取得した結果。`p95SpreadMs` は3本の位置差、`p95DriftMs` は曲時計との差の95パーセンタイル。`missing` は再生中でなかった音源の延べ検出回数。スピーカーから耳までの遅延は含まない。
- G-1 と G-2 の `display.frameTimes` は本編全体、上り、下り、通算33小節目、バースト直後2拍の描画間隔。`detour` は場面曲の全区間、`rejoin` は本線へ戻った最初の1小節。該当区間がなければその項目は出ない。

G-2 の保持中に返る相棒の光だけを比較するには、3Dで同じ記録をもう一度再生する。試行前に Studio の Workspace の真偽値属性 `G2PartnerPulse` を `false` にし、比較後は元の値に戻す。未設定時はオン。切り替わるのは耳と中央ランプの縁に返る色だけで、打撃、個人判定、協力報酬、音は同じ。

### Studio で走行画面を検査する

Play 中のクライアントで選択画面まで戻って、以下のファイルの内容を一つずつ実行する。パッド操作や他の試行を重ねない。いずれも Studio 専用で、`mise run check` とは別に行う。

| 検査 | 確認すること |
|---|---|
| [verify_g1_rails](../../../../../games/tandem-rails/playtest/verify_g1_rails.luau) | 本線・共通曲・寄り道で、左右の線路の等長性、白線での形と位置、協力記号の両端、モデルの再利用を調べる |
| [verify_g2_framing](../../../../../games/tandem-rails/playtest/verify_g2_framing.luau) | 実際のカメラで判定線の幅、頭と耳の余白、構図から戻る処理を確認する |
| [verify_g2_rails](../../../../../games/tandem-rails/playtest/verify_g2_rails.luau) | 練習・本線・追跡・食器棚を2周し、記号の位置、保持の連続性、解除、接続、モデルの再利用を調べる |
| [verify_rhythm_riders](../../../../../games/tandem-rails/playtest/verify_rhythm_riders.luau) | 両モードでアバターと仮人形の高さ、車体の動き、狭い画面での耳と判定線の余白を調べる |
| [verify_rhythm_sight](../../../../../games/tandem-rails/playtest/verify_rhythm_sight.luau) | 両モードで譜面が小物に隠れないか、本線・寄り道・左右反転で調べる。動きを減らした状態も対象にする |
| [verify_g2_mix](../../../../../games/tandem-rails/playtest/verify_g2_mix.luau) | 最初の8小節を両席で成功させ、その後は入力を止める。編成が1→2→3→2→1と変わる間、目盛り、音量、消音中の再生位置を確認し、約35秒でメニューへ戻る |
| [verify_rhythm_ride](../../../../../games/tandem-rails/playtest/verify_rhythm_ride.luau) | 音の読込失敗、準備中と演奏中の中止、開始案内、4判定の位置と色、両モードの表示切替、通常画面の復元を調べる |

## 結果の読み方

- Studio の `presentation` は実際に使った表示方式。両モードの `display` には画面寸法、表示・各パッドの補正値、動きを減らす設定を記録する。G-2 の3Dでは `partnerPulse` も記録する。`display.frameTimes` の `bar33` は33小節目、`burst` は実際のバーストから2拍分の描画間隔。バーストがなければ後者は記録しない。
- `dropped` は予約失敗と即時音の空き不足、`audioDeferred` は次の枠への繰り越し。繰り越しがあれば `audioDeferrals` に予約を試みた時刻、狙った打点、移動後の打点が残る。実際に耳に届いた時刻は別途測る。
- `clear` は最後まで曲が進んだことを示す。両席とも全ミスでも曲は終わる。方式の違いは得点率、席別の PERFECT・GREAT・GOOD・MISS、長押し完遂率、協力判定の種類ごとの成立数で読む。
- 同期失敗は、一方以上の指定入力が成立しない場合、両者が入力したが GREAT 未満の判定を含む場合、残りのうち打点差が40 msを超えた場合の順に分ける。平均打点差の分母は双方の打点がある組だけ。
- 入力密度は演奏中の押下と解放を方向切替も含めて数えた値。最長無入力時間には曲頭と曲末の空白も入る。長押しを続けている時間も含むため、待たされた時間と解釈しない。
- 比較コマンドには新規経験で始めた AI 試行を1つずつ渡す。席、ペルソナ、モード以外の条件、コード、モデルが一致することを確かめ、判断期限切れや音の予約失敗がある試行は除外する。別の試行名で同一設定を繰り返しても、モデルの選択と実際のフレーム時間は変動する。
- `Front.jsonl` と `Rear.jsonl` はそれぞれ AI が担当した場合の方針履歴。`assessment.md` は AI による振り返り。面白さ、二人の一体感、聴き取りやすさは人間のペアに確かめる。
