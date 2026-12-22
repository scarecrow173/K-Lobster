# Tandem Rails の実行経路

通常対戦を評価するなら `studio-agent` を使い、4番目のクライアントを撮影する。ソロの `L` も同じAIセッションを使うが、通信と入力期限が異なるので、通常対戦の代わりにネットワーク遅延を測る用途には使えない。

```text
                         play_agent.run_session
                       /           |            \
入口                agent       studio-agent     L + live_driver
接続                play_pipe   StudioExchange   LiveExchange
ゲーム側            agent.luau  AgentBridge      LiveMatch
                      |            |             |
判断機会・操作       seat_protocol.py             SeatDecisions.luau
                      |            |             |
時計                 Lune        通常対戦         観戦専用対戦
                      \            |            /
                               Round.luau
```

## 変更する場所

| 変更対象 | 所有者 |
|---|---|
| 勝敗、コースの提示内容、猫の能力・消費・使用可否、攻撃予告、前方の可視範囲 | `Round.luau` と `GameConfig.luau` |
| 役割別のルール文と非公開情報の検査 | `seat_rules.py`。説明書を使う実験は試行で指定した事前知識を優先する |
| ペルソナ、経験、再挑戦、評価、推論クライアント | `scripts/play_agent.py`。記憶更新は `play_experience.py`、期限付き選択は `play_choice.py` |
| 通常対戦の判断機会、候補、入力列 | `seat_protocol.py`。Lune は `bind` で席別データを変換し、Studio は同じ `SeatTracker` をクライアントごとに呼ぶ |
| 観戦用の公開情報、質問、入力時刻 | `SeatDecisions.luau`。ソロの `LiveMatch` とオフライン収録の `llm_round_bridge` が利用する |
| 固定操作 | `policy.luau`。Lune の `replay` と Studio の `seat` から利用する |
| 記録の再生 | `P` → `AgentMatch` → `WatchAIReplay`。録画ファイルの再生ではなく、入力を `Round` に再適用する |

## 比較するときの境界

- 通常対戦では後席が防御の種類を知らせ、前席が `JumpLate` などで実行時刻を選ぶ。観戦用では後席が `PingJumpLate` などで通知時刻を選ぶ。既存の入力記録と実験条件を保つため、この2種類の操作契約は区別する。
- `agent` の標準構成は乗員2席とCPU猫。`studio-agent` は3席と観戦者。`L` の期限はサーバーの固定値で、ペルソナの反応時間ではない。`KL_EXPERIENCE=1` はセッション内の経験を次の試合に渡す設定で、重みを更新しない。
- `llm_match.py` は入力記録と比較用の直接推論。共通モデル接続と観戦用の質問を使うが、ペルソナ評価は実行しない。`play_screen.py` は実画面を読むWorker用で、構造化データを使う方式と分ける。
- `playtest:studio` は接続補助、`flow` はプリセット展開、OBS は映像収録。いずれも操作を決めない。

実行手順は[観戦ガイド](tandem-course-comparison.md)、ゲーム追加時の契約は[Studioアダプター](studio-agent.md)を参照。
