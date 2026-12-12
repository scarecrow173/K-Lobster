---
name: asset-pipeline
description: K-Lobster で効果音、UI アイコン、3D モデルを制作し、Asphalt で Roblox に同期するときに使う。
---

# Roblox アセット制作

着手前に対象ゲームの `phase.toml` と `docs/lifecycle.md` を確認する。Phase 1 では本番素材の制作と Cloud 同期を行わない。Phase 4 以降は各フェーズの凍結範囲を守る。ルートの同期設定は複数の素材をまとめて扱うため、実行前に対象外の素材が含まれていないか確認する。

1. 用途、サイズ、名前、既存の配色や音量を確認する。共有原盤は `assets/`、ゲーム固有の原盤は `games/<game>/assets/` に置く。
2. UI アイコンは `viewBox` と `fill="currentColor"` を持つ SVG として `assets/ui/` に保存する。Asphalt が白い PNG に変換するので、表示色は Roblox の `ImageColor3` で指定する。
3. 効果音は `lumina-sfx` で制作し、WAV を `assets/audio/` に書き出す。実際に使う音量で試聴し、レシピや素材の出典を記録する。
4. Blender の `.fbx` や `.obj` は `assets/meshes/` に保存し、Studio の 3D Importer で寸法、向き、材質を確かめる。メッシュ原盤は初期の Asphalt 設定では配信対象外。
5. `mise run assets:debug` で PNG と Luau の生成を確認する。Studio で使うときは `mise run assets:studio` を実行し、プレイテストで画像と音を確認する。
6. Luau では `require(ReplicatedStorage.Shared.generated.UiAssets)` のように生成モジュールを静的に参照する。キーは補完から選ぶ。生成ファイルに手書きの変更を加えない。
7. 公開用の同期は対象 Creator と権限を確認して `mise run assets:cloud` を実行する。`asphalt.lock.toml` をコミットし、公開ビルドに Cloud の参照が入っていることを確認する。
