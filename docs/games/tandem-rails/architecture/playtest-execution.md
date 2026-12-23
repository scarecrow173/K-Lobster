# Tandem Rails の実行経路

通常対戦を評価するときは [session](../../../platform/playtest/play-session.md) で Studio を指定し、観戦者のクライアントを撮影する。ソロの `L` と `P` も通常対戦の状態、入力記録、Heartbeat の `stepActiveMatch` を使う。`L` は LiveDriver 経由で入力を受け、接続待ちでは時計を止める。停止時計の試験ではドライバーのポーリングで進める。通常対戦のクライアント通信を調べる場合は複数 Client を使う。

```text
session / agent / studio-agent / L
                  |
     SessionConfig + PlaySession ---- input-recording / video-capture / metrics
                  |
     +------------+-------------------+
     |                                |
     AI: play_agent + seat_protocol   human / cpu / fixed-policy / recorded
     |                                |
     +------------+-------------------+
                  |
     play_pipe      StudioExchange     LiveExchange
     playRound      AgentBridge        LiveMatch
         |          通常対戦              |
         +------------ Round ------------+
```

## 変更する場所

| 変更対象 | 所有者 |
|---|---|
| 勝敗、コースの提示内容、猫の能力・消費・使用可否、攻撃予告、前方の可視範囲 | `Round.luau` と `GameConfig.luau` |
| 役割別のルール文と非公開情報の検査 | `seat_rules.py`。説明書を使う実験は試行で指定した事前知識を優先する |
| ペルソナ、経験、再挑戦、評価、推論クライアント | `scripts/play_agent.py`。記憶更新は `play_experience.py`、期限付き選択は `play_choice.py` |
| 判断機会、候補、入力列 | `seat_protocol.py` の `SeatTracker` と `input_chain`。Lune、通常対戦、ソロ観戦、直接推論の収録が共有する |
| 公開情報と入力検査 | `Round.riderView` と `Round.catView`。`SeatDecisions` は席ごとの入力を検査する。通常対戦は各クライアントに届いた情報だけを使う |
| 固定操作 | `policy.luau`。Lune の `replay` と Studio の `seat` から利用する |
| 記録の再生 | `P` → `AgentMatch` → `WatchAIReplay`。録画ファイルの再生ではなく、入力を `Round` に再適用する |

## 比較するときの境界

- 後席が防御の種類を知らせ、前席が `JumpLate` などで実行時刻を選ぶ。旧観戦用の `PingJumpLate` を含む判断ログは直接比較しない。記録済みの実入力はそのまま再生できる。
- `agent` の標準構成は乗員2席とCPU猫。`studio-agent` は3席と観戦者。`KL_EXPERIENCE=1` は従来の入口で経験を次の試合に渡す設定で、重みを更新しない。
- `llm_match.py` は入力記録と比較用の直接推論。共通モデル接続と観戦用の質問を使うが、ペルソナ評価は実行しない。`play_screen.py` は実画面を読むWorker用で、構造化データを使う方式と分ける。
- `playtest:studio` は接続補助、`flow` はプリセット展開、OBS は映像収録。いずれも操作を決めない。

実行手順は[観戦ガイド](../playtest/guides/observation.md)、ゲーム追加時の契約は[Studioアダプター](../../../platform/playtest/studio-agent.md)を参照。
