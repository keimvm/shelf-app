# Okineko の開発方針

Okineko は、ドラッグしたファイルを一時的に置ける macOS のメニューバーアプリ。
設計の判断は [PRD §2 の優先順位](docs/PRD.md#2-設計の原則)に従う。仕様を変えるときは実装と一緒に PRD を更新する。
[配布版の案内](README.md)と[開発版の操作](docs/tools.md)を区別する。ビルドとテストの手順は[開発ガイド](docs/development.md)に置く。

## 実装

- 原本は変更・移動・削除しない。シェルフからの取り出しは `.copy` のみ。削除は Okineko が作成した一時データに限る。
- ドロップ前にドラッグの内容を読まない。シェルフの表示や操作で他のアプリからフォーカスを奪わない。
- macOS 26 以降の Apple Silicon を対象に、Swift と AppKit で実装する。公開 API のみを使う。外部ライブラリはアプリ更新用の Sparkle に限る。
- App Sandbox を維持し、権限は [PRD の N2・N3](docs/PRD.md#6-非機能要件) に定めた範囲に限る。
- 既存アプリのコード・アセット・文言・名称を流用しない。

## 検証

- Swift の型やテストの場所は宣言から探す。ビルドや検証のコマンドは [Okineko の検証手順](.agents/skills/okineko-checks/SKILL.md)を参照する。スイート名と実行先は `scripts/test.sh --plan スイート名…` でビルド前に確認できる。
- 通常の検証は `scripts/test.sh` で行う。File Promise の受信中にファイルを削除する処理を変えたら、[受信と削除の順序](.agents/skills/promise-lifetime/SKILL.md)を検証する。この検証だけを行う場合は `scripts/test.sh promises` を使う。
- Mac Studio では、画面を使う Swift テストだけを共有 VM で `macvm run -- scripts/test.sh gui`、全件を `macvm test` で実行する。実ドラッグなどの[実操作の検証](docs/development.md#macos-や他のアプリとの動作を確かめる)は、Git 履歴を使わず 1 コマンドで自動的に終わるものだけを別に `macvm run --` で呼び出す。
- 見た目やボタンの動作は、まず Computer Use で確認する。繰り返しや異常系は [Swift テスト](docs/development.md#テストを書く)で検証し、アプリ間の実ドラッグやフォーカスの再現が必要なときは XCUITest を使う。
- ファイル転送の成否は保存先の内容を直接照合して判定する。[HTML を Finder に渡す検証](tests/result-lifetime/README.md#finder-に渡す)では、1 つのウインドウに保存先のフォルダを並べて使う。
- 通常テスト、画面を使う Swift テスト、アプリ間の実操作は分けて報告する。中断や未確認の項目があれば、再試行の結果と区別して残す。
- 設計が macOS の挙動に依存するときは、[検証記録](docs/verification.md)を確認する。根拠が足りなければ [開発ガイド](docs/development.md#macos-や他のアプリとの動作を確かめる)の手順で確かめ、事実・推測・未確認を分けて記録する。繰り返し使う実機検証は `tests/` に置く。
- 通常の Debug 版、インストール版、旧名の Shelf はコンテナを共有するため、実利用環境では同時に起動しない。開発版は旧版の `Shelves/` に触れず、`Okineko/` をロックしたプロセスだけが `Items.noindex/` を清掃する。同時起動や異常終了は[専用コンテナ](tests/storage-lifetime/run.py)で検証する。
