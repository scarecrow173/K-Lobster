# Tandem Rails

[ゲームのビジョン](../../../games/tandem-rails/VISION.md) · [開発段階](../../../games/tandem-rails/phase.toml) · [ゲームの実装](../../../games/tandem-rails/src/)

## 遊びを検討する

- [コンセプト比較](design/concepts/README.md) で各案の見せ場を読み比べ、個別の詳細企画書に進む。
- [6作品の画面とアクション](design/research/six-rhythm-actions.md) を踏まえ、[帆を張る、光を渡す、影で飛ぶ三つの遊び](design/comparisons/rhythm-action-directions.md)を検討中。同じ急降下を使った画面の違いも比べられる。
- [H　反撃特急](design/concepts/h-counter.md) は、片方が受けたカーブの力でもう片方が反撃する案。[最初の7作品の比較](design/research/music-action-games.md)から生まれた。
- [音楽時間とコースの同期](architecture/music-driven-course.md) で、G-1・G-2共通の走行速度の計算式と分岐を確定する手順を確認する。
- [G-2 グラフィック実装計画](architecture/g2-graphics-plan.md) で、参考画像を試遊できる画面にする手順と判断基準を確認する。
- [ゲームデザイン](design/README.md) でジャンル調査と、レール・協力・対戦の相互作用を読む。

## 動かして確かめる

- [速度演出と立体コース](architecture/speed-and-3d-course.md) で、上りから次の旋回を見せる構図、カメラ、走行音と検証順を確認する。
- **0** またはパッドの **R1** で進路を選ぶ。**G** で[二台の G-1](playtest/reports/g1-ride.md)、**9** で[一台の G-2](playtest/reports/g2-coaster.md)に乗る。[黒ひげの急降下と食器棚のカーブ](playtest/reports/g-rhythm-branches.md)で、曲、景色、二人の操作がどう変わるかを見る。
- Studio の **9** で、十字キーを使って G-2 の上りと急降下を試す。[5場面の画面と走行音の変化](playtest/reports/g2-coaster.md)を見て、[初回の人間とAIの試遊](playtest/reports/g2-ride.md)と比べる。
- [G-2 の並列シートと広げた3レーン](playtest/reports/g2-framing.md)を確認し、Studio の **8** で自分のアバターを乗せる。
- [リズムモードの試遊と評価](playtest/guides/rhythm.md) で、G-1 と G-2 を同じ条件で比較する。
- [観戦と操作](playtest/guides/observation.md) で Studio での参加、観戦、記録再生の手順を確認する。
- [技術設計](architecture/playtest-execution.md) で実行経路と入力の流れを追う。
- [プレイテスト](playtest/README.md) で過去の実験条件と結果を調べる。

[ゲーム一覧](../README.md) · [共通プレイテスト基盤](../../platform/playtest/README.md)
