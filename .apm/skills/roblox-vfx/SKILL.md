---
name: roblox-vfx
description: K-Lobster で SVG マスクと packages/vfx-kit を使い、宣言的なパーティクル演出を作るときに使う。
---

# Roblox VFX

## 接続手順

1. 白を主体にしたグレースケールの SVG マスクを `assets/vfx/` に置く。粒子の色はマスクに焼かず、プリセット側で決める。
2. `mise run assets:debug` で PNG 変換と生成参照を確認する。
3. `*.vfx.luau` に `packages/vfx-kit` の `VfxPreset` を書く。プリセットの組み合わせ方や演出の時間設計は `game-feel` に従う。
4. 実機では `Runner` に生成済みアセット ID と親を渡し、cleanup を所有側の寿命に合わせて呼ぶ。
5. `mise run validate` で負荷上限とアセット参照を確認し、Studio で実際の見え方を確かめる。

## マスクの目安

- 中心を硬く、外周を柔らかくすると発光色を乗せやすい。
- 閃光は短く小さく、残り火は少なく長めにすると輪郭が読みやすい。
- 画面を覆う常時放出は避け、重要な命中にバーストを使う。
