---
name: studio-connect
description: K-Lobster で Roblox Studio を起動・再利用し、対象プレースへの MCP 接続を確認する。Studio 起動依頼、MCP 未接続の復旧、実機テスト、画面確認、撮影の前に使う。
---

# Roblox Studio に接続する

リポジトリのルートで実行する。`<project>` は `games/` 直下のゲーム名。依頼と作業対象から一意に決まらなければ、起動前に確認する。

## 起動済みのプレースを探す

1. `mise run studio:status` で対象の Studio と Rojo の状態を読む。MCP の一覧で `Roblox_Studio` を探し、ツール定義を取得して `list_roblox_studios` を呼ぶ。クライアントに登録がない場合は下の Windows 用コマンドで照合する。
2. `<project>.rbxl` が一つだけ開いていれば再利用する。管理外の Studio も対象。候補が複数なら先頭を選ばず、対象の ID を確認する。Studio が live で MCP に見えないときは再起動せず接続を診断する。
3. 対象が開いていなければ `mise run studio:up <project>` を実行する。録画時は `mise run studio:up <project> --with-capture` を使う。別のセッションとポートが競合したら `--switch` や `studio:down` を自動で使わない。
4. 起動後は `mise run studio:status` と MCP の一覧を再確認する。起動直後は数秒おきに最大60秒待つ。対象の `id` を `get_studio_state` の `studio_id` に渡し、プレース名とモードを確認する。以後の操作にも同じ ID を明示する。

Windows では `studio:up` を `tail` などにパイプせず、単独で実行する。出力待ちが続いても、シェルを強制終了すると Rojo まで止まることがある。別のシェルから `mise run studio:status` を確認する。

Studio が管理下で起動中でも、Rojo が stale または absent ならログを確認する。同期が必要なら同じプロジェクトとポートで `mise run studio:up <project> --port <port>` を実行し、Studio の ID が変わらず Rojo が live に戻ったことを確認する。検証やビルドの後にも同期状態を確認する。

## Windows でクライアントにツールがない場合

```sh
uv run .apm/skills/studio-connect/scripts/probe.py <project>
uv run .apm/skills/studio-connect/scripts/probe.py <project> --wait 60
```

初回の照合には上段、起動後には下段を使う。[接続設定](../../../apm.yml) と同じ Studio 付属の `mcp.bat` から一時的に接続する。クライアントの MCP 登録は変更しない。一覧が空なら接続設定も確認する。`mcp.bat` がなければ Windows 版 Studio のインストール先を確認する。[Studio の初回設定](../../../README.md#roblox-studio) でサーバーを有効にして再試行する。

## 引き渡し

プレース名、モード、Rojo のポート、接続経路を報告する。プロセスの起動だけで MCP 接続済みとしない。Rojo の同期は別途プラグインの接続先を確認する。接続確認だけなら Play や編集を行わず、Studio と Rojo を残す。撮影は [movie-capture](../movie-capture/SKILL.md) に進む。
