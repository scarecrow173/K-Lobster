# PlaySession の設計

入口は試合条件と接続先を渡す。ゲーム名から実行方式を推測しない。入口別の実行クラスを増やす案では、同じ席に別の時計や記憶が割り当てられるので採用しない。

## データと所有者

- `SessionConfig` は `runtime`、`clock`、`seats`、`observers` を持つ。シナリオとゲームモードは試行データ、Client ID と出力先は接続時の引数に分ける。
- `seats` は役割名から `controller` と `persona` への対応。操作主体は `human`、`cpu`、`fixed-policy`、`agent`、`recorded`。観戦者は操作席に含めない。
- AI の `brain`、`decision`、`observation`、`experience` は試合の既定値。履歴は席ごとに分ける。推論プロセスを共有しても他席の観測を渡さない。
- `PlaySession` が実行可能性を検査し、各席の判断先と記録先を構成する。実行環境は観測と入力を運ぶ。時刻の基準は `fixed` ではシミュレーションのステップ、`paused` では回答まで停止するゲーム時計、`realtime` では進行中の試合時計。
- 入力記録は判断候補ではなく実際の入力を時刻と席付きで保存する。再生は保存順を守り、推論を起動しない。映像収録は試合を所有せず、開始に成功した録画だけを終了する。

## 実行例

リポジトリのルートで実行する。試行名は毎回変える。

```sh
mise run playtest -- session tandem-rails fixed-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/fixed-session.json
mise run playtest -- session tandem-rails mixed-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/mixed-session.json
mise run playtest -- session tandem-rails studio-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/studio-session.json --clients FRONT REAR CAT SPECTATOR
```

`fixed-session.json` は推論不要。`mixed-session.json` は前席だけがローカルモデルを使う。`studio-session.json` は通常対戦で3席のAIが経験を引き継ぐ。`--clients` はCPU以外の席を Front、Rear、Cat の順に並べ、観戦する場合だけ最後に観戦用Clientを加える。人間の席は手動で参加し、人間が前席なら手動で開始する。

| 選択項目 | 対応条件 |
|---|---|
| `runtime` | `lune` または `studio`。通常対戦の Studio は `realtime` のみ |
| `seats` | Lune の乗員は `fixed-policy`、`agent`、`recorded`、`cpu`。Studio の乗員は `human`、`agent`、`recorded`。猫は固定操作を持たず、`cpu` ならクライアント不要 |
| `agent` | `brain` は `local` / `worker`、`decision` は `direct` / `hierarchical`。`realtime` では階層型を使う。`visual` は Lune の Worker 用に描いた図で、実画面ではない |
| 記憶 | `agent.experience` はローカル専用。各席の短期履歴を別々に持つ。経験を有効にすると試合後に評価し、全AIが再挑戦を選ぶと記憶を引き継ぐ |
| `observers` | `spectator` は Studio 専用。`video-capture` を使う前にOBSの対象を観戦Clientに合わせる。ブリッジは対象ゲームを確認するが、同名の窓の席までは判別しない |

`input-recording` は `inputs.json` に自動操作の時刻、席、実入力を書き出す。人間のキーボードやCPUの内部操作は含まない。再生する席を `recorded` に変え、トップレベルの `recording` にこのファイルのパスを指定する。モードと対戦相手は収録時に合わせる。AI席がなくなったら `agent` と `assessment` を外し、Lune では `clock` を `fixed` にする。Studio は通信遅延があるため、同じ入力でも同じ結果になる保証はない。

## 移行と検証

1. 既存の実行条件を保存し、設定の不整合はモデル起動やロビー操作の前に拒否する。
2. Lune と Studio の通常対戦は同じ席別の選択肢、反応時間、入力展開を使う。人間の席に自動入力を送らない。
3. ソロ観戦と収録は同じゲーム側の入力契約へ移行する。既存の記録はプリミティブ入力として再生する。
4. 記録の有無と再生後の終局状態を比較する。共通検査、実際の試行、未検証の組み合わせを区別して残す。
