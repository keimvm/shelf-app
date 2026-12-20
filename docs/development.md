# Shelf をビルドして検証する

macOS に Xcode をインストールします。Shelf は Swift と AppKit を使います。外部ライブラリのセットアップは不要です。

初めて取得する場合は次を実行します。以降のコマンドはリポジトリのルートで実行してください。

```sh
git clone https://github.com/keimvm/shelf-app.git
cd shelf-app
```

## 作業中のソースをビルドする

```sh
scripts/build.sh
```

成功すると Release 版のパス `build/DerivedData.noindex/Build/Products/Release/Shelf.app` が出ます。ビルドだけではアプリは起動しません。

## 開発版を起動する

**ビルドしたアプリを開く前に、必要な項目を保存して起動中の Shelf を終了してください。** 通常の Debug 版、Release 版、インストール版は同じコンテナを使います。起動時の清掃で、もう一方が使用中の一時ファイルが消えるおそれがあります。

- インストールせずに試すには、出力された `Shelf.app` を開きます。[開発版の操作例](tools.md)を試せます。
- Xcode でデバッグするには、[Shelf.xcodeproj](../Shelf.xcodeproj) を開き、スキーム **Shelf** を選んで実行します。
- 手元の Mac にインストールするには、`scripts/install.sh` を実行します。Release 版をビルドし、`/Applications/Shelf.app` を置き換えて起動します。Shelf が起動中の場合や、既存のアプリの Bundle ID が `dev.keimvm.Shelf` と異なる場合は停止します。

## テストする

```sh
scripts/test.sh
```

引数なしで Swift の全テストと [File Promise の受信と削除の検証](../.agents/skills/promise-lifetime/SKILL.md)を並行して実行します。両方が成功すると終了コードは 0 です。テストのホストはショートカットを登録せず、利用中の一時ファイルも清掃しません。

### 変更した部分に絞る

| 確認する動作 | コマンド |
|---|---|
| 一覧に追加した順序 | `scripts/test.sh 'ShelfModelTests/appendKeepsOrder()'` |
| 取り出す原本と一時ファイルの識別 | `scripts/test.sh FileReferenceTests GeneratedFileTests` |
| 文章のコピーと Markdown | `scripts/test.sh TextCopyTests MarkdownTests` |
| シェルフの操作と HTML の転送 | `scripts/test.sh ShelfViewControllerTests ResultTransfersTests` |
| 受信と削除の順序だけ | `scripts/test.sh promises` |

スイート名やテスト名は空白で区切ります。複数指定しても `xcodebuild` は 1 回です。指定した名前が 1 つでも実行されなければ失敗します。`promises` は単独で使います。

同じプロセスで繰り返す場合は、名前の前に `--repeat` と回数を指定します。引数ごとの実行も合計に含みます。アプリ起動直後の動作を毎回調べるには、コマンドを分けます。

```sh
scripts/test.sh --repeat 2 ShelfModelTests 'HotKeyTests/retiredSettingsAreRemoved()'
```

失敗したら、出力の末尾にある検証用ディレクトリを確認します。Xcode が結果を作成していれば、そこにある `Shelf.xcresult` を Xcode で開けます。成功時はスクリプトがこのディレクトリを削除します。

テスト用の Debug 版が LaunchServices に残り、別の Shelf が開く場合は、次のコマンドでその登録を解除します。

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u build/DerivedData.noindex/Build/Products/Debug/Shelf.app
```

### macOS や他のアプリとの動作を確かめる

[検証記録](verification.md)で、対象の操作、OS、試作と製品の違いを確認します。画面とボタンはまず Computer Use で確認し、実ドラッグやフォーカス移動の再現には XCUITest を使います。コピーの成否は保存先の内容で判定します。

- [文章を選び、Markdown をコピーし、HTML を Safari と Finder に渡す](../spikes/integration/README.md)。専用ボードを使うので、一般クリップボードの許可画面は検証できません。
- [HTML の転送中に再変換や終了を試す](../spikes/result-lifetime/README.md#finder-に渡す)。Finder の 1 つのウインドウに保存先を並べます。
- [ペーストで受信側に見える形式を調べる](../spikes/paste/README.md)。一般クリップボードの試験は内容を上書きするため、専用の環境で行います。

## アイコンを再生成する

[scripts/make-icon.swift](../scripts/make-icon.swift) の描画を変更し、`swift scripts/make-icon.swift` を実行します。[AppIcon.appiconset](../Shelf/Resources/Assets.xcassets/AppIcon.appiconset) の PNG を確認します。

## 配布用 ZIP を作る

次のコマンドは Release 版を再ビルドし、既存の `build/Shelf.zip` を置き換えます。GitHub には公開しません。

```sh
scripts/release.sh --dry-run
```

[配布スクリプト](../scripts/release.sh)は署名を保つために `ditto` を使います。展開後のアプリを確認するには、新しいディレクトリで署名と対応アーキテクチャを調べます。

```sh
dest=$(mktemp -d)
ditto -x -k build/Shelf.zip "$dest"
codesign --verify --strict --deep "$dest/Shelf.app"
lipo -archs "$dest/Shelf.app/Contents/MacOS/Shelf"
```

`codesign` が成功し、`lipo` に `arm64` と `x86_64` が出ることを確認します。アドホック署名の検証では、開発元の身元や Apple の公証は確認できません。

## GitHub Releases に公開する

1. [受け入れ基準](PRD.md#10-受け入れ基準)と未確認事項を確認します。配布する機能に合わせて [README](../README.md) と [開発版の操作例](tools.md) を更新します。
2. Xcode の Shelf ターゲットで **Version**（`MARKETING_VERSION`）を上げます。テストと ZIP の確認を済ませ、変更をコミットして `origin` に push します。
3. GitHub CLI（`gh`）で公開先に認証します。作業ツリーに未コミットの変更がなく、公開対象のコミットが HEAD であることを確認します。
4. **公開するときだけ** `scripts/release.sh` を引数なしで実行します。HEAD を対象に `v<MARKETING_VERSION>` のリリースを作り、`Shelf.zip` を添付します。

未コミットの変更がある場合、HEAD がリモートブランチに含まれない場合、同じタグのリリースがある場合は停止します。
