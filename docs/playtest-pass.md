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

経験更新は停止時計、見落としと入力失敗は raw データの Choice 専用。両方式を同時に使った結果ではない。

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
