# Okineko をビルドして検証する

macOS に Xcode をインストールします。Okineko は Swift と AppKit を使います。外部ライブラリのセットアップは不要です。

初めて取得する場合は次を実行します。以降のコマンドはリポジトリのルートで実行してください。

```sh
git clone https://github.com/keimvm/shelf-app.git
cd shelf-app
```

Xcode のプロジェクト、スキーム、本体のターゲット、Swift モジュールの名前は `Shelf` のままです。旧版の設定とコンテナを引き継ぐため、Bundle ID は `dev.keimvm.Shelf` を使います。

## 作業中のソースをビルドする

```sh
scripts/build.sh
```

成功すると Release 版のパス `build/DerivedData.noindex/Build/Products/Release/Okineko.app` が出ます。ビルドだけではアプリは起動しません。

Finder の選択を受け取るアプリは `Okineko.app/Contents/Helpers/OkinekoFinderService.app` に入ります。署名した本体と受信アプリにはキーを定義しません。[初回の設定](tools.md#finder-で選んだファイルを置く)で、Finder 専用のサービスを `~/Library/Services/Okinekoに置く.workflow` に保存します。開発版とインストール版でこのサービスを共有し、最後に起動した本体の場所に合わせて受信先を更新します。

## 開発版を起動する

**ビルドしたアプリを開く前に、必要な項目を保存して起動中の Okineko または旧版の Shelf を終了してください。** 通常の Debug 版、Release 版、インストール版は同じコンテナを使います。起動時の清掃で、もう一方が使用中の一時ファイルが消えるおそれがあります。

- インストールせずに試すには、出力された `Okineko.app` を開きます。[開発版の操作例](tools.md)を試せます。
- Xcode でデバッグするには、[Shelf.xcodeproj](../Shelf.xcodeproj) を開き、スキーム **Shelf** を選んで実行します。
- 手元の Mac にインストールするには、`scripts/install.sh` を実行します。Release 版をビルドし、`/Applications/Okineko.app` を置き換えて起動します。旧版の `/Applications/Shelf.app` は変更しません。Okineko または Shelf が起動中の場合や、置き換え先の Bundle ID が `dev.keimvm.Shelf` と異なる場合は停止します。

## テストする

```sh
scripts/test.sh
```

引数なしで Swift の全テストと [File Promise の受信と削除の検証](../.agents/skills/promise-lifetime/SKILL.md)を並行して実行します。両方が成功すると終了コードは 0 です。テストのホストはショートカットを登録せず、利用中の一時ファイルも清掃しません。`scripts/test.sh` は Finder サービスをテスト用アプリへのコピーから除外します。

### 変更した部分に絞る

| 確認する動作 | コマンド |
|---|---|
| 一覧に追加した順序 | `scripts/test.sh 'ShelfModelTests/appendKeepsOrder()'` |
| Finder から追加したときの表示、重複と選択の保持 | `scripts/test.sh ShelfControllerTests` |
| 初回案内、表示用との競合、サービスの更新と解除、変更されたファイルの保護 | `scripts/test.sh HotKeyTests SettingsWindowTests FinderWorkflowTests` |
| 取り出す原本と一時ファイルの識別 | `scripts/test.sh FileReferenceTests GeneratedFileTests` |
| テキストのコピーと Markdown | `scripts/test.sh TextCopyTests MarkdownTests` |
| シェルフの操作と HTML・ZIP の転送 | `scripts/test.sh ShelfViewControllerTests ResultTransfersTests` |
| ZIP の作成と展開、同名・差し替え・上限・キャンセル・選択変更 | `scripts/test.sh ZIPArchiveTests ZIPSelectionTests` |
| 受信と削除の順序だけ | `scripts/test.sh promises` |

スイート名やテスト名は空白で区切ります。複数指定しても `xcodebuild` は 1 回です。指定した名前が 1 つでも実行されなければ失敗します。`promises` は単独で使います。

同じプロセスで繰り返す場合は、名前の前に `--repeat` と回数を指定します。引数ごとの実行も合計に含みます。アプリ起動直後の動作を毎回調べるには、コマンドを分けます。

```sh
scripts/test.sh --repeat 2 ShelfModelTests 'HotKeyTests/retiredSettingsAreRemoved()'
```

失敗したら、出力の末尾にある検証用ディレクトリを確認します。Xcode が結果を作成していれば、そこにある `Shelf.xcresult` を Xcode で開けます。成功時はスクリプトがこのディレクトリを削除します。

検証用のコピーを Computer Use で操作するときは、コピー専用の Bundle ID を指定します。アプリ名で指定すると、通常の Debug 版が開くことがあります。テスト用の Debug 版が LaunchServices に残った場合は、次のコマンドでその登録を解除します。

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u build/DerivedData.noindex/Build/Products/Debug/Okineko.app
```

### macOS や他のアプリとの動作を確かめる

[検証記録](verification.md)で、対象の操作、OS、試作と製品の違いを確認します。画面とボタンはまず Computer Use で確認し、実ドラッグやフォーカス移動の再現には XCUITest を使います。コピーの成否は保存先の内容で判定します。

- [テキストを選び、Markdown をコピーし、HTML を Safari と Finder に渡す](../spikes/integration/README.md)。専用ボードを使うので、一般クリップボードの許可画面は検証できません。
- [HTML の転送中に再変換や終了を試す](../spikes/result-lifetime/README.md#finder-に渡す)。Finder の 1 つのウインドウに保存先を並べます。
- [ペーストで受信側に見える形式を調べる](../spikes/paste/README.md)。一般クリップボードの試験は内容を上書きするため、専用の環境で行います。

## アイコンを再生成する

[scripts/make-icon.swift](../scripts/make-icon.swift) の描画を変更し、`swift scripts/make-icon.swift` を実行します。[AppIcon.appiconset](../Shelf/Resources/Assets.xcassets/AppIcon.appiconset) の PNG を確認します。

## 配布用 DMG を確認する

次のコマンドは Release 版をビルドし、確認用の `build/Okineko.dmg` を作成または置き換えます。証明書や GitHub へのログインは不要です。インストール済みのアプリは変更しません。

```sh
scripts/release.sh --dry-run
scripts/dmg/check.sh
```

この DMG は、無料で配布する版と同じアドホック署名のアプリを含みます。`--dry-run` では Apple に送信せず、GitHub にも公開しません。公開中の v0.2.0 は ZIP です。

[確認スクリプト](../scripts/dmg/check.sh)は DMG を読み取り専用で開き、配置データ、背景、`/Applications` へのリンクを調べます。アプリを一時フォルダにコピーし、ビルド元との一致とアプリ名を確認します。本体と Finder サービスの両方で Bundle ID、署名、`arm64` と `x86_64` への対応を確認します。

続いて `build/Okineko.dmg` を Finder で開きます。[インストール案内](install.md)どおり、左に Okineko、右に Applications、間に右向きの矢印があることを確認します。確認後はコピーせずにディスクを取り出します。

[背景の Swift スクリプト](../scripts/dmg/background.swift)が日本語の手順と猫を描きます。[FinderLayout](../scripts/dmg/FinderLayout) は DMG のルートに `.DS_Store` として置く Finder の表示設定です。背景の参照先は `.background/install.png` です。配置を変更するときは[検証記録](verification.md#25-dmg-の表示とコピー2026-12-20)を参照してください。

## GitHub Releases に公開する

当面は Apple Developer Program に加入せず、未公証の DMG を配布します。リリースのダウンロードリンクに **未公証** と表示し、[インストール手順](install.md)に[初回の警告への対処](install-ad-hoc.md)を添えます。

1. Xcode の Shelf ターゲットで **Version**（`MARKETING_VERSION`）が未公開の番号か確認します。公開済みなら番号を上げます。[受け入れ基準](PRD.md#10-受け入れ基準)、テスト、DMG の表示とコピーを確認します。
2. 配布内容に合わせて[インストール案内](install.md)と[開発版の操作例](tools.md)を更新し、変更をコミットして `origin` に push します。GitHub CLI（`gh`）で公開先に認証します。
3. **未公証版を公開するときだけ** `scripts/release.sh --publish-ad-hoc` を実行します。
4. 公開された `Okineko.dmg` のダウンロードを確認します。[README](../README.md) のリンク、インストール手順、アイコン、更新方法を新しい配布版に合わせます。

[配布スクリプト](../scripts/release.sh)は、未コミットの変更、未 push の HEAD、公開済みのバージョンを検出すると停止します。公開時は DMG を作り直し、HEAD を対象に `v<MARKETING_VERSION>` のリリースを作成します。手元の `build/Okineko.dmg` はアップロードしません。

### 将来、公証版を公開する場合

秘密鍵付きの **Developer ID Application** 証明書と、[Apple の公証サービス](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)の認証情報を用意します。初回は `xcrun notarytool store-credentials Shelf` でキーチェーンに認証情報を保存します。次の証明書名は `security find-identity -v -p codesigning` に表示される実際の名前に置き換えます。

```sh
export SHELF_SIGN_IDENTITY='Developer ID Application: 氏名 (チームID)'
export SHELF_NOTARY_PROFILE='Shelf'
```

上の手順 3 で **公証版を公開するときだけ** `scripts/release.sh` を引数なしで実行します。アプリのコピーと DMG に署名し、DMG を Apple に送ります。公証の承認、チケットの添付と検証がすべて成功した場合に限り公開します。失敗しても未公証版には切り替えません。
