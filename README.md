![K-Lobster](assets/branding/k_lobster.svg)

# K-Lobster

Roblox で遊びのアイデアを試し、手応えのあるものをゲームに育てるためのモノレポです。[Sandbox](games/sandbox/VISION.md) は同期や素材の動作を試す小さなプレースです。

## 開発に参加する

[開発ライフサイクル](docs/lifecycle.md) では、`phase.toml` の読み方と、試作から公開後の運用まで各段階で何を確かめるかを説明しています。Sandbox から始めるなら、[現在の段階](games/sandbox/phase.toml) と [目指す手触り](games/sandbox/VISION.md) をあわせて見てください。

ゲーム同士で共通の処理は共有ライブラリにまとめています。たとえば [Sandbox の Rojo プロジェクト](games/sandbox/default.project.json) は [CoreUtils](packages/core-utils/src/init.luau) をプレースに組み込み、クライアントとサーバーが同じ計算を使えるようにしています。

[ドキュメント一覧](docs/README.md) · [開発方針](AGENTS.md) · [設計判断](docs/decisions/) · [タスク](mise.toml) · [検査の入口](scripts/validate.luau)

## 初めて Sandbox を開くとき（Windows）

Git、[mise](https://mise.jdx.dev/)、Roblox Studio を用意し、リポジトリのルートで実行します。

```powershell
mise trust
mise install
mise run setup
mise run check
mise exec -- rojo plugin install
```

初回は Studio の Rojo プラグインで Settings > Automation > Auto Connect をオンにします。以降は `mise run studio:up sandbox` で Rojo の起動後に Sandbox が開きます。同期先を確認してから Play を押します。

新規ゲームは `mise run game:new obby-rush` で作成します。`mise run studio:status` で一覧を確認し、終了時は `mise run studio:down obby-rush` を使います。

Rojo で同期するスクリプトは、Studio 上で編集すると次の同期で変更が失われることがあります。ファイル側で編集し、Studio ではプレイ中の見え方や挙動を確かめます。VS Code で [Luau Language Server](https://github.com/JohnnyMorganz/luau-lsp) を使う場合は、モジュールを追加した後に補完が効かなければ `mise run sourcemap sandbox` で Studio 上の配置との対応を更新します。

## エージェントから操作する

Rojo はファイルの変更を Studio に反映します。MCP ではエージェントが起動中のアプリを調べたり操作したりできます。初回セットアップ後は [接続設定](apm.yml) を確認してから、Codex または Claude Code でリポジトリを開き直します。接続状態は Codex CLI の `codex mcp list`、Claude Code の `/mcp` で確認できます。

### Context7

Luau、Wally、Blink の最新ドキュメントをエージェントが参照するための MCP です。Studio を起動していない状態でも使えます。`apm install` が接続設定を書き出すため、追加の手順はありません。レート制限を上げたい場合だけ、[Context7](https://context7.com) で API キーを作り、クライアント側の設定に追加します。

### Audio Studio

BGM と効果音をローカル生成する MCP です。Windows では NVIDIA GPU と ffmpeg が必要で、Stable Audio 3 の重みは Hugging Face のログインとライセンス承認が必要です。初回だけ、GPU の空きとディスク容量を確認してから次を実行します。

```powershell
uvx --python 3.11 --torch-backend cu126 --from audio-studio-mcp==1.3.1 audio-studio-mcp setup
```

モデルとキャッシュで約 14 GB のディスクを使います。ダウンロードが終わったらエージェントを開き直し、`assets/audio/bgm_*.wav` の生成と `mise run validate` のループ検査を依頼します。CI ではこの MCP を起動せず、既存の WAV とバリデータだけで検査します。

### Roblox Studio

Assistant の **… → Manage MCP Servers** で **Enable Studio as MCP server** をオンにします。エージェントが接続すると緑の表示に接続数が出ます。複数のプレースを開いているときは、操作の前にエージェントにプレース名を確認してもらいます。[Studio の接続手順](https://create.roblox.com/docs/studio/mcp)

### OBS Studio

「ツール」→「WebSocket サーバー設定」でサーバーを有効にし、表示されたパスワードをリポジトリ直下の `.env` に `OBS_WS_PASSWORD` として設定します。録画シーンに Studio のプレイ画面を追加します。録画形式は Hybrid MP4、フレームレートは 60 fps を推奨します。

収録台本の `cinematic` / `debug` モードと `capture:doctor`・`capture:verify`・`capture:export` の使い方は [movie-capture](.apm/skills/movie-capture/SKILL.md) を参照してください。

### Blender

Blender を一度起動して終了し、PowerShell で APM の設定と同じ版のアドオンをインストールします。

```powershell
$blender = (Get-Content .mcp.json -Raw | ConvertFrom-Json).mcpServers.blender
mise exec -- uvx $blender.args[0] install-addon
```

1. Blender の **Edit → Preferences → Add-ons** で **MCP for Blender** を有効にします。
2. 3D Viewport で `N` を押し、サイドバーの **MCP for Blender → Connect to MCP server** を選びます。
3. エージェントに「今のシーンのオブジェクト名を教えて」と依頼し、Outliner の表示と照らし合わせます。

## 素材を手元で試す

画像や音は、原盤を Asphalt で変換し、ゲームから生成された参照を使います。変換だけを試すなら `mise run assets:debug`、手元の Studio で使うなら `mise run assets:studio` を実行します。同期だけでは画面に表示されたり音が鳴ったりしないので、素材を使う場面をプレイして確認してください。

Blender のモデルは Studio の 3D Importer でプレビューし、キャラクターと並べたときの大きさや向きを確かめます。

同じ `assets/` にある [ブランドロゴ](assets/branding/) は README から直接表示するためのものです。ゲームへの配信には使いません。

## Open Cloud の API キーを設定する

手元での確認にはキーは不要です。Cloud 同期では [Asphalt の設定](asphalt.toml) に含まれるほかの素材もアップロードの対象になります。公開を依頼されたときは、Sandbox の仮素材などが混ざっていないか、所有者とあわせて確認してください。

1. [Creator Dashboard](https://create.roblox.com/dashboard) で所有者を選び、**API Keys → Create API Key** を開きます。Assets の読み書きに必要な権限を選び、キーを作成してコピーします。[Roblox のキー設定ガイド](https://create.roblox.com/docs/cloud/auth/api-keys)
2. ルートに `.env` がなければ [`.env.example`](.env.example) をコピーします。`ASPHALT_API_KEY` の行頭の `#` を外し、`=` の後ろにキーを貼り付けます。キーはチャットやコミットに含めないでください。
3. [asphalt.toml](asphalt.toml) の `creator` が選んだ所有者と一致するか確認します。ここまでの操作で素材はアップロードされません。

すでに `mise.local.toml` で環境変数を管理している場合は、`.env` の代わりに `[env]` で `ASPHALT_API_KEY = { value = "<取得したキー>", redact = true }` と設定できます。この場合、同じプロジェクトの他のタスクにもキーが渡ります。

## クレジット

[pipeline_probe_click.wav](assets/audio/pipeline_probe_click.wav) は [Lumina SFX v1.5.0](https://github.com/LuminaBench/lumina-sfx/blob/v1.5.0/LICENSE) の `settings-tab-walnut-detent` による試聴用の音です。原音は FillSoko の [Light Switch ON / OFF](https://freesound.org/people/FillSoko/sounds/257958/)（CC0-1.0）です。
