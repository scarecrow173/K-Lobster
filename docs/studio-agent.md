# Studio で別のゲームを動かす

既存の Agentic Playtest の設定、ペルソナ、`agent.txt`、`agent.luau` を用意したゲームに `games/<game>/playtest/studio_agent.py` を追加する。Studio の各 Client は AgentBridge で観測と入力を受け付ける必要がある。

```sh
mise run playtest -- studio-agent <game> <run> --trial 0 --preset local-hierarchical --clients <client-id> ...
```

- `add_arguments(parser)` でゲーム専用の引数を登録する。
- `prepare_trial(args, folder, trial, read)` で試行のコピーに追加席や設定を反映する。`read(path)` は JSON を読む。追加設定がなければ両関数とも `pass` でよい。
- `Driver` は `play_studio_agent.RoundDriver` を継承する。`roles` は観戦席を含む Client ID の順序、`rules` は AI 席名から指示文への辞書。`trial` の `team` と `players` のキーを `rules` に合わせる。
- `state_key` は `observeJSON` の `states` 内のキー。状態には秒単位の `elapsed` が必要。共通側は `snapshotAge` と往復時間の半分を加算し、`countdowns` に列挙した残り時間から同じ秒数を引く。
- `async start_round(self, observed)` で席を準備し、`self.act({"event": "start", "view": ...})` の `Ready` を確認してゲームを開始する。開始後の `await self.observe_roles()` から基準席の `(state, elapsed, received)` を取り、`self.sync_clock(elapsed, received)` を呼ぶ。
- `step(self, observed)` は各席の観測から新しい判断機会だけを `self.submit_event(role, request, context)` に渡す。`request` には自席で見える情報だけを含める。進行中は `None`、終了時は通常の Agent の結果辞書を返す。共通側が `events` を付ける。
- `input_chain(self, request, action, context)` は観測時点からの秒数と入力名の組を順に返す。無操作は空リスト。`sources` に追加の依存ファイルを `Path` で列挙すると比較用ハッシュに含まれる。

実装例は `games/tandem-rails/playtest/studio_agent.py`。接続と入力予約だけを試す最小例は `scripts/test_playtest.py` の `test_studio_single_player_adapter_drives_bridge`。
