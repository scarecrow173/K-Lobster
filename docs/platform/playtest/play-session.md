# PlaySession の設計

入口は試合条件と接続先を渡す。ゲーム名から実行方式を推測しない。入口別の実行クラスを増やす案では、同じ席に別の時計や記憶が割り当てられるので採用しない。

## データと所有者

- `SessionConfig` は `runtime`、`clock`、`seats`、`observers` を持つ。シナリオとゲームモードは試行データ、Client ID と出力先は接続時の引数に分ける。
- `seats` は役割名から `controller` と `persona` への対応。操作主体は `human`、`cpu`、`fixed-policy`、`agent`、`recorded`。観戦者は操作席に含めない。
- AI の `brain`、`decision`、`observation`、`experience` は試合の既定値。履歴は席ごとに分ける。推論プロセスを共有しても他席の観測を渡さない。
- `PlaySession` が実行可能性を検査し、各席の判断先と記録先を構成する。実行環境は観測と入力を運ぶ。時刻の基準は `fixed` ではシミュレーションのステップ、`paused` では回答まで停止するゲーム時計、`realtime` では進行中の試合時計。
- 入力記録は判断候補ではなく実際の入力を時刻と席付きで保存する。再生は保存順を守り、推論を起動しない。映像収録は試合を所有せず、開始に成功した録画だけを終了する。

## モード固有の実行経路

同じゲームでも時計や席構成が異なるモードは、`config.json` の `sessionVariants` に列挙する。ゲームの `studio_agent.py` が `session_transport(args, trial)` で実行関数を返し、`validate(trial)` でそのモードの席と記録を検査する。プリセットと明示的なセッション設定はどちらも `PlaySession` に集約される。長い記録を含む Lune 試行は `play_pipe.run_driver` の標準入力で渡せる。

[Tandem Rails のリズムモード](../../games/tandem-rails/playtest/guides/rhythm.md) は共有画面を使う例。Studio の CPU 席はこの構成で `host: "studio-client"` を指定する。以下の通常対戦はサーバーが CPU を担当する。

## 実行例

リポジトリのルートで実行する。試行名は毎回変える。

```sh
mise run playtest -- session tandem-rails fixed-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/fixed-session.json
mise run playtest -- session tandem-rails mixed-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/mixed-session.json
mise run playtest -- session tandem-rails studio-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/studio-session.json --clients FRONT REAR CAT SPECTATOR --studio-server SERVER
mise run playtest -- session tandem-rails host-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/studio-host-session.json --clients FRONT --studio-server SERVER
```

`fixed-session.json` は推論不要。`mixed-session.json` は前席だけがローカルモデルを使う。`studio-session.json` は通常対戦で3席のAIが経験を引き継ぐ。`--clients` はCPUとサーバー直結のAIを除いた席を Front、Rear、Cat の順に並べ、観戦する場合だけ最後に観戦用Clientを加える。人間の席は手動で参加し、人間が前席なら手動で開始する。

| 選択項目 | 対応条件 |
|---|---|
| `runtime` | `lune` または `studio`。通常対戦の Studio は `realtime` のみ |
| `seats` | 両環境で `fixed-policy`、`agent`、`recorded`、`cpu`。Studio のみ `human` も指定できる。Studio では CPU 以外の参加席が最低一つ必要 |
| `agent` | `brain` は `local` / `worker`、`decision` は `direct` / `hierarchical`。`realtime` では階層型を使う。`visual` は Lune の Worker 用に描いた図で、実画面ではない |
| 記憶 | Local と Worker の両方で、各席の `experience` が `agent.experience` より優先される。経験を有効にした全席が再挑戦を選ぶと、同じ実行内で一度だけ再戦する |
| `observers` | `spectator` は Studio 専用。`video-capture` を使う前にOBSの対象を観戦Clientに合わせる。ブリッジは対象ゲームを確認するが、同名の窓の席までは判別しない |

`input-recording` は `inputs.json` にラウンドが受理した操作を保存する。人間のキーそのものではなく防御や移動を記録し、CPU乗員の合図と応答も含む。CPU猫の自動攻撃はルール側の時刻で再現する。Studio では `--studio-server` に同じテストのサーバーIDを指定する。送信ログは通信診断用で、記録の代用にはしない。

再生する席を `recorded` に変え、`recording` に記録ファイルのパスを指定する。モードと対戦相手は収録時に合わせる。AI席がなくなったら `agent` と `assessment` を外し、Lune では `clock` を `fixed` にする。Studio は通信遅延があるため、同じ入力でも同じ結果になる保証はない。

## 席の実行先

`runtime` は試合全体の時計と状態を持つ。Studio の `seats.<役割>.host` は人間が `studio-client`、CPU が `studio-server`、記録再生が `external`。固定操作は `studio-client` または `lune`、AI は `external`、`lune`、`studio-server` のいずれか を選ぶ。先に書いた値が既定値。

`studio-host-session.json` では前席の固定操作を Lune で実行し、後席を Studio の CPU が担当する。Lune は別の試合を進めない。AI席の Lune はモデルが選んだ操作を自席の入力列に変換・検査し、推論は外部モデルが行う。どちらも観測と入力には専用の Studio Client が必要。人間と組むときは Front を `{"controller":"human"}`、Rear を `{"controller":"agent","host":"lune"}` にし、前席の人が試合を開始する。

## 人間が参加する場合とAI専用Clientを省く場合

```sh
mise run playtest -- session tandem-rails human-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/human-session.json --studio-server SERVER --clients FRONT REAR
mise run playtest -- session tandem-rails server-a --variant Hybrid --trial 10 --session games/tandem-rails/playtest/server-session.json --studio-server SERVER
```

前者は前席で J を押し、後席AIの接続後に `Front ready` と表示されたら 5 で開始する。後者は前後席とも `host` が `studio-server` のデータ観測AI。Studio の Play でサーバーを指定し、開いている Client は観戦のままにできる。人間と組むときは前者の後席の `host` を `studio-server` にして `--clients FRONT` だけを渡す。

サーバー直結では外部モデルが判断し、Studio の通常ロビーで確保した席に入力する。自席の情報をサーバーから直接読むため、クライアントへの通信遅延や表示の評価には使えない。実画面の観測には席専用の Client が必要。強制終了で席を解放できなかった場合は Studio のテストを停止して再開する。

## 実画面と経験の選び方

Studio で前席に人間、後席に画像対応 Worker を割り当てる例。前席と後席の Client をこの順に指定し、後席の Worker には実行先の `workers/Rear/spec.md` を渡す。前席の人が開始する。

```json
{
  "runtime": "studio",
  "clock": "realtime",
  "agent": {"brain": "worker", "decision": "hierarchical"},
  "seats": {
    "Front": {"controller": "human"},
    "Rear": {"controller": "agent", "host": "lune", "perception": "screen-data",
             "multimodal": true, "experience": "persistent", "profile": "player-001"},
    "Cat": {"controller": "cpu"}
  },
  "observers": ["input-recording"]
}
```

`perception` の既定は `data`。視認性だけを調べるなら `screen` と `experience: "none"` を選び、`profile` を外す。判断時の局面情報は自席の画面、席名、合法操作に限る。`screen-data` は構造化情報も渡す。画像対応は利用者が `multimodal` で宣言する。撮影失敗時は試行を中止する。撮影と回答の時間も入力期限に含むため、評価前に `missedDeadline` を確認する。画像席の操作確率は Worker が選んだ操作を 1 として記録するため、モデルの確信度としては使えない。

| `experience` | 試合をまたぐ記憶 |
|---|---|
| `none` | 引き継がない |
| `session` または `true` | 同じ実行内の再戦に引き継ぐ |
| `persistent` | 前回の保存内容を読み、試合後に更新する |
| `fork` | 保存済みの内容から開始し、結果を今回の実行先だけに書く |

保存先は `captures/playtest/<game>/profiles/<profile>/<role>.json`。名前を省略するとペルソナ名を使う。同じ席とペルソナで復元する。キャプチャを一括削除すると保存した経験も消える。

## 移行と検証

1. 既存の実行条件を保存し、設定の不整合はモデル起動やロビー操作の前に拒否する。
2. Lune と Studio の通常対戦は同じ席別の選択肢、反応時間、入力展開を使う。人間の席に自動入力を送らない。
3. ソロ観戦と収録は同じゲーム側の入力契約へ移行する。既存の記録はプリミティブ入力として再生する。
4. 記録の有無と再生後の終局状態を比較する。共通検査、実際の試行、未検証の組み合わせを区別して残す。
