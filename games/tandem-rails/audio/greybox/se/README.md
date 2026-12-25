# 曲ごとの操作音を聴き比べる

[試聴曲と編成](../interactive/README.md) · [効果音の選び方](../../../../../docs/games/tandem-rails/design/concepts/g-rhythm-action/audio.md#4-曲ごとに作る効果音パターン)

左右の打音は片側だけでも区別できるよう、低く厚い音を P1 に、短く明るい音を P2 に割り当てた。ステレオではそれぞれの席に少し寄せ、二人で鳴らす音を中央に置いた。まず同じ列を上から下へ、次に一つの曲を左から右へ聴き比べる。

| 曲 | P1 | P2 | 協力 | 受け渡し | バースト | ミス |
|---|---|---|---|---|---|---|
| 糸巻きリレー | [左](g1/left.wav) | [右](g1/right.wav) | [合流](g1/together.wav) | [返答](g1/pass.wav) | [解放](g1/burst.wav) | [失敗](g1/miss.wav) |
| 猫の足音 | [左](g2/left.wav) | [右](g2/right.wav) | [合流](g2/together.wav) | [返答](g2/pass.wav) | [解放](g2/burst.wav) | [失敗](g2/miss.wav) |
| 工作台の冒険 | [左](common/left.wav) | [右](common/right.wav) | [合流](common/together.wav) | [返答](common/pass.wav) | [解放](common/burst.wav) | [失敗](common/miss.wav) |
| 黒ひげの大追跡 | [左](boss/left.wav) | [右](boss/right.wav) | [合流](boss/together.wav) | [返答](boss/pass.wav) | [解放](boss/burst.wav) | [失敗](boss/miss.wav) |
| ティーカップの抜け道 | [左](cupboard/left.wav) | [右](cupboard/right.wav) | [合流](cupboard/together.wav) | [返答](cupboard/pass.wav) | [解放](cupboard/burst.wav) | [失敗](cupboard/miss.wav) |

## 聞き分ける手掛かり

- **糸巻きリレー**　木の糸巻きの太い音と小さな留め具の音。二つの糸巻きがぶつかって重なる。
- **猫の足音**　柔らかい肉球と硬い爪。押し続けると低く喉が鳴る。
- **工作台の冒険**　作業台を叩く木槌と金具。保持中は木の軸が回る。
- **黒ひげの大追跡**　太鼓の皮と縁。重い着地と皮をこするざらつき。
- **ティーカップの抜け道**　カップの底と縁を叩くスプーン。陶器と布のこすれる音。

G-2 では次の4種類も使う。「糸巻きリレー」は単打だけで遊ぶため、保持や方向転換の音を使う場面はない。

| 曲 | 保持 | 解除 | 方向切替 | 再入力 |
|---|---|---|---|---|
| 猫の足音 | [持続](g2/hold.wav) | [離す](g2/lift.wav) | [反転](g2/turn.wav) | [押し直す](g2/repeat.wav) |
| 工作台の冒険 | [持続](common/hold.wav) | [離す](common/lift.wav) | [反転](common/turn.wav) | [押し直す](common/repeat.wav) |
| 黒ひげの大追跡 | [持続](boss/hold.wav) | [離す](boss/lift.wav) | [反転](boss/turn.wav) | [押し直す](boss/repeat.wav) |
| ティーカップの抜け道 | [持続](cupboard/hold.wav) | [離す](cupboard/lift.wav) | [反転](cupboard/turn.wav) | [押し直す](cupboard/repeat.wav) |

## 音の出典と加工

Sound で5曲それぞれの接触音をまとめた素材を1本ずつ、摩擦や回転などの持続音をまとめた素材を1本生成した。これらを切り分け、同じ道具の音を重ねて打点と余韻を整えた。ボス曲の保持には太鼓の素材の末尾を使った。継ぎ目は等電力でクロスフェードした。

曲をまたいでも同じ反応だと分かるように、同じく Sound で制作した[初版の効果音](../README.md#効果音)を重ねた。元の打音、同期、バースト、ミス、保持、解除、切替、再入力の短い成分を使っている。全ファイルは試作用の48 kHz・16 bit・ステレオ WAV。
