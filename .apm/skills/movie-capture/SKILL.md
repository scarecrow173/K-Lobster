---
name: movie-capture
description: K-Lobster でゲームの PV、プレイ動画、リプレイ映像、バグ再現動画を OBS で収録するときや、録画の黒画面・尺・構図を検査するときに使う。
---

# OBS でゲームを撮影する

`games/<game>/src/shared/captures/` から目的に合う台本を選ぶ。再現手順を見せるなら HUD を残す `debug`、PV なら `cinematic` を使う。台本に `mode` がなければ `cinematic`。新しい台本は `packages/replay-director/src/CaptureScene.luau` の型に合わせ、`mise run validate` で確認する。

## 撮影前

1. [studio-connect](../studio-connect/SKILL.md) で撮影対象のプレースに接続し、`roblox-studio-workflow` に従って台本と照合する。初回の OBS 設定は README の「OBS Studio」を参照する。
2. `mise run capture:bridge` を再利用するか起動する。Studio MCP の Edit で `game:GetService("HttpService").HttpEnabled` を読み、実際の値を `mise run capture:doctor -- --game sandbox --http-enabled true` に渡す。無効なら許可されたローカルテスト中だけ有効にし、元の値を控える。
3. 対象のウィンドウと音声入力を確認する。別の録画中やドライランでは撮影しない。最小化されていたら手前に表示してよいか確認する。Play 開始後にも診断し、指定された画質を満たさない場合は撮影前に伝える。

## 撮影と確認

Studio MCP の Client で次の例の台本 ID を差し替える。

```luau
return game.ReplicatedStorage.__K_LOBSTER_AGENT:Invoke("captureScene", "sandbox_pv_cut01")
```

`ok` と `dryRun` を確認し、`outputPath` を次のコマンドに渡す。`--min-duration` は台本の尺を再生速度で割った秒数にする。

```sh
mise run capture:verify -- <outputPath> --min-duration 5
mise run capture:export -- <outputPath>
```

切り抜き範囲が不明なら映像から実測して `--crop 幅:高さ:X:Y` を指定する。以前のウィンドウ座標を流用しない。`preview.jpg` で主役の見切れ、編集パネルやメニューの映り込み、カメラの始点と終点を確認する。原本を残し、書き出した動画のパスと `metadata.json` の実測値、未確認点を報告する。平均 fps だけでコマ落ちなしとは判定しない。

失敗時も、自分が開始した Play とブリッジだけを止める。変更した HTTP 設定を戻し、HUD とカメラの復元を確認する。`captures/` の動画を許可なく公開・コミットしない。
