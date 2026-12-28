# kami-browser の決まりごと

- 仕様の正本は `docs/spec.md`。「決定」は持ち主が決めたもの。「案」はまだ決まっていないので、作る前に確認する。
- 進め方は FlowNote（tappoi800/flownote）と同じ。Swift と XcodeGen、ビルドとテストは GitHub Actions の Mac、変更はブランチから PR で main へ、配信は TestFlight。
- 閲覧履歴、ブックマーク、パスワード、署名に関わる値（.p8 など）は、リポジトリにもログにも入れない。
- ほかのプロジェクトのコードを使うときは、ライセンスと著作権表示を残す。
