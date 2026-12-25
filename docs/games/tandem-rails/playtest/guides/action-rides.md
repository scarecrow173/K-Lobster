# G-1X・G-2X の遊び方

[面白さの仮説と場面写真](../../design/research/rhythm-cooperation.md) · [動作確認の記録](../reports/action-rides.md) · [元の G-1・G-2](rhythm.md)

一画面で二人が同じ曲を走る Studio 用の試作。通常コースは予備拍の後に約90秒続く。チーズは二人の取り分。接触しても次の障害物に挑める。

## 発車する

[音源の準備](../../../../../games/tandem-rails/audio/greybox/interactive/README.md)を済ませ、リポジトリ直下で `mise run studio:up tandem-rails` を実行する。Studio の Play で「コースと役職を選択」を開く。ゲーム画面を一度クリックし、上段のボタンか次のショートカットで選ぶ。

| キー | パッド | モード | 手元の担当 | 相棒 |
|---|---|---|---|---|
| **H** | 十字キー左 | G-1X　シーソーリレー | 左の赤い車 | 右の青い車 |
| **K** | 十字キー右 | G-2X　ふたりの大跳躍 | ハンドル | ジャンプ |
| **U** | L1 / LB | G-2X　ふたりの大跳躍 | ジャンプ | ハンドル |

- 操作案内が出たら **×（PlayStation）/ A（Xbox）/ Space** を押して離す。画面下で分担を確認できる。
- パッド1台またはキーボードだけなら相棒は CPU。2台で遊ぶときはモードを選ぶ前に両方接続する。1台目が手元の担当、2台目が相棒になる。キーボードは1台目と同じ席を動かす。
- **Backspace** または画面右下の「戻る」で中断できる。従来の **G** と **9** は譜面を打つ3D、**6** と **7** は2Dのまま。
- 最初は「標準」で同じ場面を繰り返す。**0 / R1** で進路を切り替えてから選ぶと、「黒ひげの大追跡」「食器棚」「おまかせ」「本線のみ」も試せる。

## G-1X　飛ばして、返してもらう

赤と青で同じ操作を使う。**× / A / Space** を押すと跳ぶ。空中でもう一度押すと急降下する。

1. まず、倒れている糸巻きを手前から跳び越える。猫の前足が線路をふさぐときも同じ。
2. 自分の車の色と同じ、縁が光る台が来たら、その上で踏み込む。反対側の車が浮き上がる。
3. 自分が高く飛んだら糸巻きの上では待つ。チーズを取った後、次の台へ下りるところで押し返す。浮かなかったら小さく跳んで自力で抜ける。

最初の台を一度わざと見送ってみる。相棒が自分で跳んでから、次の台でこちらに返せるか。取り逃したチーズは埋め合わせなくていい。

## G-2X　飛ぶ前に二人で進路を決める

**ハンドル** は十字キーの左右、キーボードなら **← / →** または **A / D**。木箱を避け、踏み切る前に車輪を合わせよう。車線変更の途中で跳んでも、空中ではその横位置のまま進む。空中から押し続けた方向へは動かない。着地後に改めて押すと曲がれる。

**ジャンプ** は **× / A / Space**。短く押して離すと小跳び。金色のバネに向かう間に押しておき、そのまま乗ると大きく跳ねる。飛んでから一度離し、もう一度着地まで押せば衝撃が和らぐ。

| どこから跳ぶ？ | 二人の動き |
|---|---|
| 金色のバネから大ジャンプ | 正面の赤い柵を越えてチーズを取る |
| 初めから青緑の門の側で小跳び | 糸巻きを越し、そのまま門をくぐる |
| バネに乗ったが溜めが浅かった | 糸巻きを越して着地したら、すぐ反対側の門へ曲がる |

**K** で最初のバネに合わせ、飛んでから逆方向を押してみる。車体はまっすぐ柵を越す。次は **U** で同じ場所を走る。ジャンプ担当が浅く踏むと、CPU は着地を待ってから門へ切り返す。

## 操作を記録して検証する

メニューからの試遊は手軽さを優先する。後で比較する入力ファイルが必要なときは、[共通の実行手順](rhythm.md)に沿ってセッションから始める。

```sh
mise run playtest -- doctor tandem-rails
mise run playtest -- session tandem-rails relay-example --variant G-1X --trial 10 --session games/tandem-rails/playtest/rhythm-fixed.json
mise run playtest -- session tandem-rails jump-example --variant G-2X --trial 10 --session games/tandem-rails/playtest/rhythm-fixed.json
```

各試行名は未使用のものにする。既定曲は G-1X が「糸巻きリレー」、G-2X が「猫の足音」。曲をそろえるには両方に `--rhythm-song common` を付ける。進路の指定には `--rhythm-route boss` や `--rhythm-route cupboard` を使う。

ローカル推論の準備ができていれば、両席を Agentic Playtest で走らせられる。AI は8小節ごとに方針を決め、見えている地形と車体の状態に応じて操作する。CPU は同じ操作処理で連携を狙い続ける。画面の読みやすさは人が確かめる。

```sh
mise run playtest -- flow tandem-rails relay-agents --flow g1x-local
mise run playtest -- flow tandem-rails jump-agents --flow g2x-local
```

人とローカル AI の例。Studio を Play にし、メニューで待機する。対象のクライアント ID を指定し、コマンドから操作案内が出てから出発する。

```sh
mise run playtest -- session tandem-rails human-shared --variant G-2X --trial 10 --session games/tandem-rails/playtest/rhythm-studio.json --clients STUDIO_ID --wait-for-pad
```

[入力再生の手順](rhythm.md)で元の試行と同じモードを指定する。発展形の Studio 表示は3Dのみ。両席を再生した試行に `compare_rhythm.py --replay` を使うと、全入力、通過と衝突の順序、得点、編成履歴を照合できる。通常の G-1 と G-2 の譜面比較表は発展形には使わない。

地上だけで曲がれる G-2X は `workshop-v3`。旧版の入力は異なる配置と操作を前提にしているため、現行版での再生はできない。旧版の結果同士は引き続き照合できる。G-1X は `workshop-v2` のまま。
