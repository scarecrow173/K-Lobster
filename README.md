![K-Lobster](assets/branding/k_lobster.svg)

# K-Lobster

Roblox で遊びのアイデアを試し、手応えのあるものをゲームに育てるためのモノレポです。[Sandbox](games/sandbox/VISION.md) は同期や素材の動作を試す小さなプレースです。

ゲームごとに試作から公開までの段階を分けています。コードや素材の不整合は自動検査に任せ、次の段階に進むかは実際に遊んで判断します。[開発方針](AGENTS.md) · [段階を分ける理由](docs/decisions/stage-gates.md) · [タスク](mise.toml)

## 初めて Sandbox を開くとき（Windows）

Git、[mise](https://mise.jdx.dev/)、Roblox Studio を用意し、リポジトリのルートで実行します。

```powershell
mise trust
mise install
mise run setup
mise run check
mise exec -- rojo plugin install
mise run serve
```

ターミナルを開いたまま、Studio で `build/sandbox.rbxl` を開きます。Plugins の Rojo でターミナルに表示された接続先を選び、同期する変更を確認します。接続先が Sandbox なら Play を押し、Output で起動を確認します。

## エージェントから操作する

Rojo はファイルの変更を Studio に反映します。MCP ではエージェントが起動中のアプリを調べたり操作したりできます。初回セットアップ後は [接続設定](apm.yml) を確認してから、Codex または Claude Code でリポジトリを開き直します。接続状態は Codex CLI の `codex mcp list`、Claude Code の `/mcp` で確認できます。

### Roblox Studio

Assistant の **… → Manage MCP Servers** で **Enable Studio as MCP server** をオンにします。エージェントが接続すると緑の表示に接続数が出ます。複数のプレースを開いているときは、操作の前にエージェントにプレース名を確認してもらいます。[Studio の接続手順](https://create.roblox.com/docs/studio/mcp)

### Blender

Blender を一度起動して終了し、PowerShell で APM の設定と同じ版のアドオンをインストールします。

```powershell
$blender = (Get-Content .mcp.json -Raw | ConvertFrom-Json).mcpServers.blender
mise exec -- uvx $blender.args[0] install-addon
```

1. Blender の **Edit → Preferences → Add-ons** で **MCP for Blender** を有効にします。
2. 3D Viewport で `N` を押し、サイドバーの **MCP for Blender → Connect to MCP server** を選びます。
3. エージェントに「今のシーンのオブジェクト名を教えて」と依頼し、Outliner の表示と照らし合わせます。

## Open Cloud の API キーを設定する

Studio 内で素材を試すだけならキーは不要です。アップロード先が決まったら、次の手順で準備します。

1. [Creator Dashboard](https://create.roblox.com/dashboard) で所有者を選び、**API Keys → Create API Key** を開きます。Assets の読み書きに必要な権限を選び、キーを作成してコピーします。[Roblox のキー設定ガイド](https://create.roblox.com/docs/cloud/auth/api-keys)
2. ルートに `.env` がなければ [`.env.example`](.env.example) をコピーします。`ASPHALT_API_KEY` の行頭の `#` を外し、`=` の後ろにキーを貼り付けます。キーはチャットやコミットに含めないでください。
3. [asphalt.toml](asphalt.toml) の `creator` が選んだ所有者と一致するか確認します。ここまでの操作で素材はアップロードされません。

すでに `mise.local.toml` で環境変数を管理している場合は、`.env` の代わりに `[env]` で `ASPHALT_API_KEY = { value = "<取得したキー>", redact = true }` と設定できます。この場合、同じプロジェクトの他のタスクにもキーが渡ります。

## クレジット

[sandbox_tab.wav](assets/audio/sandbox_tab.wav) は [Lumina SFX v1.5.0](https://github.com/LuminaBench/lumina-sfx/blob/v1.5.0/LICENSE) の `settings-tab-walnut-detent` による試聴用の音です。原音は FillSoko の [Light Switch ON / OFF](https://freesound.org/people/FillSoko/sounds/257958/)（CC0-1.0）です。
