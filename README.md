![K-Lobster](assets/branding/k-lobster.svg)

# K-Lobster

Roblox ゲームの開発用モノレポです。`games/sandbox/` は Studio 同期を試せる小さなプレースで、`packages/core-utils/` はゲーム間で共有する Luau ライブラリです。

## 初回セットアップ

Git と [mise](https://mise.jdx.dev/getting-started.html) を入れ、リポジトリのルートで実行します。

```sh
mise trust
mise install
mise run setup
mise run assets:debug
mise run check
```

`setup` は Wally の依存関係を導入し、APM のスキルと MCP 設定を配置します。使用するパッケージと MCP サーバーは [`apm.yml`](apm.yml) に定義し、解決結果を `apm.lock.yaml` に記録しています。セットアップ後はリポジトリのルートでエージェントを開き直してください。

## 開発フェーズ

作業前に対象ゲームの `phase.toml` を確認します。[Sandbox の宣言](games/sandbox/phase.toml) と [各フェーズでできること・移行条件](docs/lifecycle.md) を参照してください。エージェントに「sandbox を Phase 2 に進めたい」と依頼すると、`phase-gate` が条件を一つずつ確認します。

## テストとビルド

`mise run test` は `games/` と `packages/` 配下の `*.spec.luau` を実行し、一時ディレクトリでフェーズ検査の動作も確かめます。新しい spec は `function(test)` を返し、`test("テスト名", function() ... end)` でテストを登録してください。Roblox 固有の API を使う処理は Studio のプレイテストで確認します。

`mise run validate` でフェーズごとの規約を検査できます。`mise run check` はこの検査に加えて、整形チェック、Selene、単体テスト、全ゲームの Rojo ビルドを実行します。生成した `build/sandbox.rbxl` は Studio で開けます。GitHub Actions も Pull Request と `main` への push で同じタスクを実行します。

各コマンドは [開発ガイド](AGENTS.md) にまとめています。

## Studio で編集・プレイする

1. `mise exec -- rojo plugin install` で Rojo プラグインを導入します。
2. `mise run serve` を実行し、Studio でプレースを開きます。Rojo プラグインから `localhost:34872` に接続します。
3. Play を押すと、クライアントの Output に `Sandbox ready (50%)` が出ます。サーバーは `ReplicatedStorage` の `SandboxProgress` 属性に `0.5` を設定します。

クライアントとサーバーは `require(ReplicatedStorage.CoreUtils)` で同じライブラリを読み込みます。VS Code で補完を使うには [Luau Language Server](https://github.com/JohnnyMorganz/luau-lsp) を入れ、`mise run sourcemap` で Instance とソースの対応表を生成してください。Rojo の構成変更やアセット同期でモジュールが増えたら再生成します。

## MCP の設定

`mise run setup` を実行すると、APM が Codex 用の `.codex/config.toml` と Claude Code 用の `.mcp.json` に `Roblox_Studio` と `blender` を登録します。Codex ではプロジェクトを信頼した上で `codex mcp list` を実行します。Claude Code で確認が表示されたらプロジェクトの MCP 設定を承認し、`/mcp` でサーバーを確認します。

### Roblox Studio

最新版の Studio で Assistant を開き、`… → Manage MCP Servers → Enable Studio as MCP server` を有効にします。APM の `Roblox_Studio` 定義は Windows 用で、`%LOCALAPPDATA%\Roblox` にある `mcp.bat` を起動します。macOS では `/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP` を引数なしで起動するサーバーを、`Roblox_Studio_macOS` などの別名でクライアントに登録します。

クライアントを開き直し、Studio 側に緑の接続表示が出ることを確認します。複数のプレースを開いている場合は、`list_roblox_studios` で操作対象を確認してください。[Roblox 公式手順](https://create.roblox.com/docs/studio/mcp)

### Blender

1. Blender をインストールします。`mise exec -- uvx mcp-for-blender@2.5.0 install-addon` で付属のアドオンを配置します。
2. Blender の Preferences → Add-ons で **MCP for Blender** を有効にします。3D Viewport のサイドバーを `N` で開き、BlenderMCP パネルから `localhost:9876` で接続を開始します。
3. クライアントから Blender のシーン情報を取得します。クライアントが `uvx` を見つけられない場合は、`mise which uvx` が返す実行ファイルのフォルダを `PATH` に追加し、クライアントを開き直します。

モデルの原盤は `assets/meshes/` に書き出し、Studio の 3D Importer で寸法と材質を確認します。[MCP for Blender の手順](https://github.com/ahujasid/mcp-for-blender)

## アセットの同期

リポジトリのロゴは `assets/branding/` に置きます。README などの文書から直接参照します。Asphalt の同期対象は `asphalt.toml` に登録したゲーム用素材です。

- `assets/ui/` のアイコンは `currentColor` の SVG で保存します。Asphalt が白い PNG に変換するので、Roblox では `ImageColor3` で着色できます。
- `assets/audio/` には `lumina-sfx` で制作した WAV を置きます。試聴用の `sandbox-tab.wav` は Lumina SFX v1.5.0 の `settings-tab-walnut-detent` から生成しました。レシピ内の録音は FillSoko の [Light Switch ON / OFF](https://freesound.org/people/FillSoko/sounds/257958/)（CC0-1.0）です。[Lumina SFX のライセンス](https://github.com/LuminaBench/lumina-sfx/blob/v1.5.0/LICENSE)
- ゲーム固有の素材は `games/<game>/assets/` にまとめ、配信する素材を `asphalt.toml` の入力に追加します。

`mise run assets:debug` は `build/assets-debug-*/` に作業コピーを作ります。`debug` ターゲットが出力したファイルの PNG シグネチャを検証し、隔離した Studio 用の `content` ディレクトリで生成した Luau 参照が同じ PNG を指すことを確認します。API キーと Studio 本体は不要です。

Studio で素材を使うには `mise run assets:studio` を実行します。Rojo が `games/sandbox/src/shared/generated/` の生成モジュールを同期します。たとえば `ImageLabel` には次のように画像を指定できます。

```luau
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UiAssets = require(ReplicatedStorage.Shared.generated.UiAssets)
local image = Instance.new("ImageLabel")
image.Image = UiAssets["sandbox-marker.svg"]
image.ImageColor3 = Color3.fromRGB(40, 180, 190)
```

### Open Cloud に同期する

Phase 1 では Cloud に同期しません。公開前に `asphalt.toml` の入力を確認し、Sandbox の仮素材はアップロード対象から外してください。

`asphalt.toml` の `creator` に、アップロード先の Roblox アカウントまたはグループを設定します。`asset:read` と `asset:write` を許可した Open Cloud API キーは、リポジトリのルートにある `.env` に `ASPHALT_API_KEY=<取得したキー>` の形式で設定します。`.env` がない場合は [`.env.example`](.env.example) をコピーしてください。mise は `assets:cloud` の実行時にこのファイルを読み込みます。

`mise.local.toml` を使う場合は、同ファイルの `[env]` に `ASPHALT_API_KEY = { value = "<取得したキー>", redact = true }` を追加します。`.env` と `mise.local.toml` はどちらも Git の除外対象です。

設定後、`mise run assets:cloud` を実行します。生成した `asphalt.lock.toml` をコミットし、続けて `mise run build` を実行すると Cloud の参照がプレースに入ります。[Asphalt 2.0.2](https://github.com/jackTabsCode/asphalt/tree/v2.0.2)
