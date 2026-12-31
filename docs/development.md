# Okineko をビルドして検証する

macOS 26 以降の Apple Silicon の Mac に Xcode をインストールします。Okineko は Swift と AppKit を使います。初回ビルド時に Xcode がアプリ更新用の [Sparkle](https://sparkle-project.org/) 2.11.0 を取得するため、ネット接続が必要です。[ライセンス](../Shelf/Resources/Sparkle-LICENSE.txt)はアプリに同梱します。

初めて取得する場合は次を実行します。以降のコマンドはリポジトリのルートで実行してください。

```sh
git clone https://github.com/keimvm/shelf-app.git
cd shelf-app
```

Xcode のプロジェクト、スキーム、ターゲット、Swift モジュールの名前は `Shelf` のままです。旧版の設定とコンテナを引き継ぐため、Bundle ID は `dev.keimvm.Shelf` を使います。

## 作業中のソースをビルドする

```sh
scripts/build.sh
```

成功すると Release 版のパス `build/DerivedData.noindex/Build/Products/Release/Okineko.app` が出ます。ビルドだけではアプリは起動しません。

## 開発版を起動する

**ビルドしたアプリを開く前に、必要な項目を保存して起動中の Okineko または旧版の Shelf を終了してください。** 通常の Debug 版、Release 版、インストール版は同じコンテナを使います。開発版がすでに一時フォルダを使用中なら、後から開いた開発版はそのまま終了します。

Shelf v0.2.0 と Okineko v0.3.0 はこの制限に従わず、互いの一時ファイルを消すことがあります。Okineko v0.3.1 以降はこの 2 つと保存先を分け、旧版の終了後に残った一時ファイルも清掃しません。

- インストールせずに試すには、出力された `Okineko.app` を開きます。[開発版の操作例](tools.md)を試せます。
- Xcode でデバッグするには、[Shelf.xcodeproj](../Shelf.xcodeproj) を開き、スキーム **Shelf** を選んで実行します。
- 手元の Mac にインストールするには、`scripts/install.sh` を実行します。Release 版をビルドし、`/Applications/Okineko.app` を置き換えて起動します。旧版の `/Applications/Shelf.app` は変更しません。Okineko または Shelf が起動中の場合や、置き換え先の Bundle ID が `dev.keimvm.Shelf` と異なる場合は停止します。

## テストする

Mac Studio では対象の作業ツリーから次のコマンドを実行します。ホストは画面をロックしたままで構いません。画面を使うテストは共有 VM `macvm-gui` のログインセッションで動かします。

| 検証する範囲 | コマンド |
|---|---|
| 通常の検証。ウインドウの表示や入力先の切り替えを必要としない | `scripts/test.sh` |
| 画面を使う Swift テストだけ。シェルフの開閉、キー入力、設定画面など | `macvm run -- scripts/test.sh gui` |
| 上の両方を一度に実行 | `macvm test` または `macvm test all` |
| [アプリ間の実ドラッグとキー入力](../tests/shelf-window/README.md) | `macvm run --artifact build/shelf-window/results -- tests/shelf-window/run.sh run` |
| [猫の間の移動・追加と作成した PDF の追加](../tests/shelf-window/README.md#猫の間のドラッグだけを確かめる) | `macvm run --artifact build/shelf-window/results -- tests/shelf-window/run.sh run --transfer` |
| [猫の仕分けとドロップ先](../tests/shelf-window/README.md#猫の仕分けだけを確かめる) | `macvm run --artifact build/shelf-window/results -- tests/shelf-window/run.sh run --cats` |

`macvm` が見つからない場合は `~/.local/bin/macvm` を使います。`macvm test` は VM 内で `scripts/test.sh` を呼び出し、引数をそのまま渡します。引数なしの既定は手元の Mac で通常、共有 VM（`MACVM=1`）と GitHub Actions（`GITHUB_ACTIONS=true`）で全件です。VM で通常の検証だけを行うには `macvm test normal` を使います。共有 VM を使わない開発環境では、画面が使えるセッションで `scripts/test.sh gui` または `scripts/test.sh all` を実行します。

手元で `xcode-select -p` が Command Line Tools を指している場合、`scripts/build.sh` と `scripts/test.sh` は実行中だけ `/Applications/Xcode.app` を使います。`DEVELOPER_DIR` を指定していればそちらを優先します。単独でツールを使うときも、`scripts/with-xcode.sh xcodebuild -version` や `scripts/with-xcode.sh xcrun --find xcresulttool` で同じ環境を選べます。

VM の出力を保存するには、`macvm test …` や `macvm run …` の先頭の `macvm` を [`scripts/vm-check.sh`](../scripts/vm-check.sh) に置き換えます。標準出力と標準エラーを実行ごとに別の `build/macvm.*` に保存し、末尾 20 行を表示して元の終了コードを返します。実操作用に `cats`（猫の仕分け）、`transfer`（猫の間のドラッグ）、`drag`（通常のドラッグ）、`keyboard`（[キー入力](../tests/keyboard/README.md)）も指定できます。それぞれ 1 回の VM 呼び出しで結果フォルダも回収します。キー入力の終了コード 4 は一部未確認です。

開発手順やエージェント向けの指示を変更したときは、[開発手順の Evals](../tests/agent-evals/README.md) でソースの検索、ツールの選択、VM への引数とログの扱いを再検証できます。

通常の検証（`normal`）には次の項目が含まれます。すべて成功すると終了コードは 0 です。テストのホストはショートカットを登録せず、利用中の一時ファイルも清掃しません。

- 画面を使わない Swift テストを実行します。画面に出さずにビューやボタンを調べるテストも含みます。[テストの選択、集計、検証用アプリの終了判定](../tests/test_execution.py)自体も検査します。
- [File Promise の受信と削除](../.agents/skills/promise-lifetime/SKILL.md)と[専用ボードでのペースト](../tests/paste/README.md)を検証します。一般クリップボードは使いません。
- [HTML 転送](../tests/result-lifetime/README.md)と[表示の比較](../tests/appearance/README.md)に使うアプリをビルドし、[性能](../tests/performance/README.md)と[シェイク](../tests/shake/README.md)の計測コードと集計を検査します。
- 画面のコードを含めずに、`Items` 単体、`Drag` と診断ログ、`Items` と `Cats` の組み合わせをそれぞれ型検査します。
- [検証用アプリの準備](../tests/prepare.py)を実際のビルドと同じ手順でソースのコピーに適用し、起動せずに型検査します。実操作用のドライバも型検査し、Python とシェルスクリプトの構文を確認します。検証用の設定やクリップボードは、コピーの `main.swift` から [AppSession](../Shelf/App/AppSession.swift) に渡します。

通常と全件の検証では、Debug 版とテストのビルド後に、Swift テストと検証用アプリの型検査を並行して進めます。画面テストだけを実行するときは、ペーストや File Promise の別検証と検証用アプリのビルド・型検査を省きます。

Swift テスト同士は、Xcode から実行するときも 1 つのプロセスで 1 件ずつ実行します。ウインドウ、キー入力、メインスレッドを共有するため、並列にすると[互いの待ち時間で失敗します](verification.md#63-テストの組み直し2026-12-25)。

スクロールバーの表示は Mac の設定によらず「スクロール時」に固定し、常に表示する場合の配置は個別のテストで確かめます。

### 変更した部分に絞る

[ShelfTests](../ShelfTests/) では、通常テストを製品の [Shelf](../Shelf/) と同じ分類に、画面を使うテストを [Screen](../ShelfTests/Screen/) に置いています。複数の部品にまたがる動作は、次の表で探せます。

| 確認する動作 | コマンド |
|---|---|
| 起動時の組み立て、ショートカットと Esc、設定の反映、終了時に残るもの | `macvm test AppSessionTests AppTerminationTests HotKeyTests` |
| メニューバーの件数と項目、設定画面、形式ごとの設定 | `macvm test AppMenuTests SettingsWindowTests ToolSettingsTests` |
| 更新の検証と再起動時の確認 | `macvm test AppUpdaterTests` |
| ドラッグの検知、シェイクから受け取るまで、ドロップ前に内容を読まないこと | `macvm test ShakeDetectorTests GlobalDragMonitorTests DragMonitoringTests DropTargetTests ShakenShelfTests` |
| ドロップとペーストで受け入れる形式、値を要求する時点 | `scripts/test.sh InboundReaderTests PastePolicyTests PasteAndDropTests` |
| ドラッグで渡す内容と、渡した後に残る項目 | `macvm test DragOutTests ResultDragTests RemovalTests` |
| 一時ファイルの保存、渡した後の再読み込み、保持期限と削除 | `scripts/test.sh TemporaryStorageTests HandedOutFilesTests GeneratedFileTests` |
| 原本の移動、差し替え、上書き保存 | `scripts/test.sh FileReferenceTests DocumentSaveTests` |
| カードのメニュー、開いた原本の追跡 | `macvm test CardMenuTests OpeningOriginalsTests` |
| PDF の作成、写真やスキャンの文字認識、本文、名前、Markdown の確認とコピー | `scripts/test.sh FormTests TextCopyTests NameCopyTests MarkdownTests` |
| HTML と ZIP の作成、結果の転送、失敗時の案内 | `scripts/test.sh ZIPArchiveTests ZIPSelectionTests ResultTransfersTests ResultFailureTests` |
| 猫の切り替え、受け取り、移動、箱、次回への保存 | `macvm test CatSwitchingTests CatDropTests CatHandoverTests CatMoveTests CatBoxTests CatRestartTests WorkspaceTests` |
| 作業場の登録、猫の配置、クリックでの開閉 | `macvm test RegisteringTests CatRowTests PocketTests` |
| 選択順とページをまたぐ操作 | `macvm test ShelfSelectionTests ShelfPagingTests` |
| 画面を開かずに使う猫の選択、コピー、ZIP 作成、休止 | `scripts/test.sh CatLifecycleTests` |
| 開閉の途中の操作、画面の端と画面の取り外し | `macvm test ShelfMotionTests ShelfVisibilityTests ScreenAreaTests ShelfPlacementTests` |
| カードの表紙の内容、読み直す条件と保持した表紙を捨てる時点 | `macvm test ShelfCardPreviewTests KeptCoverTests` |
| キーボードだけの操作、キー入力を返す時点 | `macvm test ShelfKeyboardTests KeyboardPreviewTests PasteKeyTests QuickLookTests KeyboardShortcutTests` |
| HTML・SVG のプレビュー、HTML の PDF 化、ページの切り替え、フォルダの許可と取り消し | `macvm test WebPreviewFileTests WebPreviewTests HTMLPDFTests SettingsWindowTests` |
| すべての大きさと状態での重なり、ボタンの名前、文字のコントラスト | `macvm test ShelfAppearanceTests VisibleShelfTests` |
| まとめて届いたファイルの件数、順序、失敗と表示 | `macvm test FilePromiseTests PromisePresentationTests ShelfAppearanceTests` |
| ポインタ進入後の再確認、押したカードの操作、遅いディスク | `scripts/test.sh ShelfModelTests ShelfRefreshTests VolumeQueuesTests CardTests CardClickTests DragOutTests` |
| 診断ログに残してよいエラー情報 | `scripts/test.sh DiagnosticLogTests` |
| 受信と削除の順序だけ | `scripts/test.sh promises` |

スイート名やテスト名は空白で区切ります。名前を指定すると通常・画面の分類にかかわらず、その指定分を実行します。画面を使うものが 1 つでも含まれる場合は `macvm test` を使います。指定した名前が 1 つでも実行されなければ失敗します。`promises` は単独で使います。

スイート名と実行先を先に確かめるには `scripts/test.sh --plan --repeat 2 FileReferenceTests OpeningOriginalsTests` のように指定します。ソースから名前と画面の要否を調べ、実行コマンドを表示します。ビルドや VM の起動は行いません。名前が違えば候補があるときだけ表示して終了コード 2 を返します。個別のメソッド名は対象外です。

同じプロセスで繰り返す場合は、名前や `gui` などの前に `--repeat` と回数を指定します。引数ごとの実行も合計に含みます。アプリ起動直後の動作を毎回調べるには、コマンドを分けます。

```sh
scripts/test.sh --repeat 2 ShelfModelTests 'HotKeyTests/retiredSettingsAreRemoved()'
```

失敗したら、出力の `ShelfTests/ファイル名:行: テスト名: 内容` で場所を確認します。Xcode のテスト一覧に失敗の詳細がない場合は、テスト名と実行ログの ✘ の行を表示します。詳しい記録は、末尾に表示される検証用ディレクトリにあります。VM では `macvm` が表示する成果物の場所を確認します。ビルドの記録は `Build.xcresult`、テストの記録は `ShelfTests.xcresult` を Xcode で開きます。成功時はスクリプトがこのディレクトリを削除します。

検証用のコピーを Computer Use で操作するときは、コピー専用の Bundle ID を指定します。アプリ名で指定すると、通常の Debug 版が開くことがあります。テスト用の Debug 版が LaunchServices に残った場合は、次のコマンドでその登録を解除します。

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u build/DerivedData.noindex/Build/Products/Debug/Okineko.app
```

### テストを書く

失敗したときに何が失われるかを決め、その結果を直接確かめられる最小の構成を選びます。たとえば、書き出したファイルの内容は保存先で、失敗後の表示や再試行はビューで、他のアプリにキー入力が戻るかは実操作で確かめます。同じ条件の組み合わせを各段階で繰り返す必要はありません。

- 1 スイートを同名の Swift ファイル 1 つに置きます。条件だけが異なる例は `@Test(arguments:)` にまとめます。
- ウインドウ、メニューバー、入力先の切り替え、システムのイベント監視を使うテストは [Screen](../ShelfTests/Screen/) に、そこでだけ使う共通の準備は [Screen/Fixtures](../ShelfTests/Screen/Fixtures/) に置きます。画面を必要としないケースはスイートを分け、共通の準備を [Support](../ShelfTests/Support/) で共有できます。
- [実行スクリプト](../scripts/test_runner.py)は名前指定時も Xcode の一覧とファイルごとの `@Test` の件数を照合します。無効なテスト、一覧の重複、存在しない指定は失敗です。実行後は、成功したテストと指定分が一致すること、各引数の結果が重複せず、指定回数すべて成功したことを確認します。
- テストを統合・削除するときは、元の入力と期待結果をどこで検証するか確かめます。[検出力の比較例](verification.md#71-テストの分担と検出力2026-12-28)では、同じ製品の実行行を照合し、検証用コピーに同じ誤りを入れて、以前に検出できたものが引き続き失敗するかを調べました。

| 確かめること | 使うもの |
|---|---|
| 値や規則、ファイルの読み書き | 製品の型と [TestFiles](../ShelfTests/Support/TestFiles.swift)・[TestClipboard](../ShelfTests/Support/TestClipboard.swift) |
| シェルフの中身とボタン | [ShelfViewFixture](../ShelfTests/Support/ShelfViewFixture.swift) を継承する |
| ウインドウ、猫、キー入力 | [ShelfControllerFixture](../ShelfTests/Screen/Fixtures/ShelfControllerFixture.swift) を継承する。作業場も使うなら [CatsFixture](../ShelfTests/Screen/Fixtures/CatsFixture.swift) |
| 部品のつなぎ方（ショートカット、メニュー、設定、シェイク、終了） | [AppFixture](../ShelfTests/Screen/Fixtures/AppFixture.swift)。製品と同じ `AppSession.start` で組み立てる |

- **時間**　取り消し期限や表示時間は [TestClock](../ShelfTests/Support/TestClock.swift) の `advance(by:)` で進めます。製品側は [MainClock](../Shelf/Items/MainClock.swift) を通して待ちます。アニメーションやディスクの変化のように、システムの通知を待つしかないときだけ `waitUntil` を使います。
- **操作**　ボタンやカードは [Events.swift](../ShelfTests/Support/Events.swift) の `click`・`press` か `performClick` で押し、画面に出る文字、渡した内容、残った項目で判定します。内部の変数だけを確かめるテストは書きません。
- **後始末**　ファイルは `TestFiles`、設定は `TestDefaults`、ペーストボードは `TestClipboard` に置きます。利用者のコンテナに何も残しません。
- **見た目**　[ShelfStates.swift](../ShelfTests/Support/ShelfStates.swift) に状態を加えると、はみ出し、重なり、コントラストの検査と[表示の比較](../tests/appearance/README.md)の両方に入ります。

### macOS や他のアプリとの動作を確かめる

[検証記録](verification.md)で、対象の操作、OS、試作と製品の違いを確認します。[tests/](../tests/) には、必要なときに個別に実行する実機検証を置いています。実際のキー入力、アプリ間のドラッグ、性能計測は `scripts/test.sh` の範囲外です。

Mac Studio ではホストのロックや権限を変更せず、画面を使う自動検証を共有 VM で実行します。たとえば `macvm run -- tests/markdown/run.sh` で Markdown の複数選択を調べられます。記録を残すには `macvm run --artifact リポジトリ内の相対パス -- コマンド` を使います。

共有 VM は全作業ツリーで 2 台です。3 件目からは受付順に待ちます。Git 履歴は転送されません。1 コマンドで自動的に終わる検証を選びます。以下のうち、人の操作を待つ試験、ターミナルを 2 つ使う試験、Git 履歴を使う比較や性能計測は、それぞれの手順に対応した専用の検証機で行います。

画面とボタンはまず Computer Use で確認し、実ドラッグやフォーカス移動の再現には XCUITest を使います。コピーの成否は保存先の内容で判定します。

専用の検証機でポインタやキーを自動で動かす場合は、実行するターミナルに許可が要ります。macOS 27.3 では、**システム設定 > プライバシーとセキュリティ > システムとアプリの保護の上書き** にターミナルを追加し、**システム保護を上書き** を選びます。**アクセシビリティ** の一覧には追加できません。全データの読み書きや入力の監視まで含む広い許可なので、検証が終わったら外してください。

- [100 件から選んだ資料だけを Markdown の確認時に読み取るか調べる](../tests/markdown/README.md)。終了まで前面アプリを切り替えないでください。
- [Finder から HTML をドラッグし、クイックルックの表示、フォルダの許可、リンク先への接続を調べる](../tests/web-preview/README.md)。共有 VM で `macvm run -- /usr/bin/python3 tests/web-preview/run.py` を実行します。
- [テキストを選び、Markdown をコピーし、HTML を Safari と Finder に渡す](../tests/integration/README.md)。専用ボードを使うので、一般クリップボードの許可画面は検証できません。
- [リリース候補から Finder、メール、Safari に渡す](../tests/integration/README.md#3-件から選んだ-2-件を渡す)。原本、メールの添付、保存したファイル、展開後の内容を照合します。
- [HTML の転送中に再変換や終了を試す](../tests/result-lifetime/README.md#finder-に渡す)。Finder の 1 つのウインドウに保存先を並べます。
- [ペーストで受信側に見える形式を調べる](../tests/paste/README.md)。一般クリップボードの試験は内容を上書きするため、専用の環境で行います。
- [製品で一般クリップボードから追加し、入力先と許可を確かめる](../tests/clipboard/README.md)。クリップボード、ポインタ、キー入力を使うので、個人のデータがない Mac だけで実行します。
- [複数の画面、Spaces、混んだメニューバーでシェルフと設定画面の位置を調べる](../tests/displays/README.md)。`quiet` はポインタと入力先を変えずに数秒で終わります。`all --take-over` は画面、ポインタ、入力先を数分間占有し、Stage Manager も切り替えるので、作業中の Mac では実行しないでください。
- [明るい書類や写真の前で、文字とボタンの読みやすさを比べる](../tests/appearance/README.md)。色、文字、余白、カードの上の通知を変更したら実行します。`draw` は画面に何も出さずに画像を保存します。
- [応答時間、待機負荷、メモリの増加を測る](../tests/performance/README.md)。カードの描画、項目の追加、取り出し、ZIP を変更したら、`/usr/bin/python3 tests/performance/run.py timing --against origin/main` で前後を比べます。大量の File Promise の受信とポインタ進入は、画面のロック中でも `/usr/bin/python3 tests/performance/run.py timing --many --against origin/main` で比べられます。[基準機での実測と採用した基準](verification.md#44-待機負荷応答時間大量ファイルの基準852026-12-23)を参照してください。
- [シェイクの出しやすさと誤検知を、実際の手の動きで測る](../tests/shake/README.md)には、`/usr/bin/python3 tests/shake/run.py record` を実行します。装置と画面の組み合わせ 1 つにつき 22 回ドラッグします。感度の値を変えるときは、保存した記録に候補の値を当てて前後を比べます。
- [実ドラッグの途中でシェルフを開閉する](../tests/shelf-window/README.md)には、`macvm run --artifact build/shelf-window/results -- tests/shelf-window/run.sh run` を実行します。約 3 分間、ポインタとキーが自動で動きます。シェイクの後始末や開閉の演出を変更したら実行します。`run.sh check` はポインタとキーに触れず、続けざまの開閉だけを約 1 分で調べます。
- [キーが元のアプリに届くかを、実際のキー入力で調べる](../tests/keyboard/README.md)。シェルフの表示、クリック、キーボード操作の後と、日本語入力の途中を試します。`tests/keyboard/run.sh build` と `check` は作業中でも実行できます。`run` は約 2 分間、ポインタ、キー入力、クリップボードを占有するので、使う人の了承を得てから実行してください。入力先、ショートカット、キー操作を変更したら実行します。
- [渡した一時ファイルを遅い受け取り先が読み直せるか調べる](../tests/direct-drag/run.py)には、`/usr/bin/python3 tests/direct-drag/run.py` を実行します。約 3 分かかり、ポインタは動きません。製品のドラッグ処理が書いた URL を別の Sandbox で読み、保存した内容を照合します。先頭だけ読んで 120 秒後に開き直す `peeking`、送信側が終了する前の保持と終了時の清掃も判定します。`--revision コミット` を付けると、そのコミットの製品コードで比較用の表だけを作れます。
- [渡した一時ファイルを Finder と Web ページに落とす](../tests/direct-drag/apps.py)には、専用の検証機で `/usr/bin/python3 tests/direct-drag/apps.py` を実行します。約 2 分かかります。最初の十数秒はポインタが自動で動くので、マウスに触れずに待ちます。同名のファイルがない専用フォルダと、40 MB のディスクイメージだけを使います。`--mail` を付けると、代わりにメールの新規メッセージに落とします。添付を手で戻して照合し、最後に保存せずに閉じます。送信はしません。
- [ドラッグ中の原本の差し替え、ディスクの取り外し、応答しないサーバー、多くの原本、iCloud Drive を試す](../tests/originals/README.md)。原本の照合、アクセス権、待ち時間、使えない項目の表示を変更したら実行します。Finder と Web ページには `/usr/bin/python3 tests/direct-drag/apps.py --originals` で渡し、ドロップの直前に改名した原本と、元の名前で作った別のファイルを区別できるか調べます。
- [合計 4 GB ちょうどの ZIP を作り、渡して展開する](../tests/large-zip/run.py)には、`tests/large-zip/run.py` を実行します。空き容量が 12 GB 以上必要で、約 10 秒かかります。ZIP の作成か結果の書き込みを変更したら実行します。
- [容量不足、強制終了、再マウントを試す](../tests/storage-failure/run.py)には、`/usr/bin/python3 tests/storage-failure/run.py` を実行します。24 MB のディスクイメージだけを満杯にし、Mac のディスクは使い切りません。
- [作業場が起動し直しても残るか調べる](../tests/workspaces/run.py)には、`/usr/bin/python3 tests/workspaces/run.py` を実行します。毎回専用の Bundle ID を発行し、終了している間に原本を改名、移動、上書き保存、差し替えます。箱に入れた後のアクセス権と、同時に使える件数を超えたときの復帰も確かめます。ファイル番号を再利用する場合の照合には、使い捨ての FAT32 のディスクイメージをマウントし、試験後に取り外します。ウインドウは出しません。
- [同時起動と異常終了後の清掃を調べる](../tests/storage-lifetime/run.py)。共有 VM では `macvm run -- /usr/bin/python3 tests/storage-lifetime/run.py --current` で開発版を確認します。旧版との相互動作を含めるには、タグ `v0.2.0` と `v0.3.0` のある作業ツリーで `/usr/bin/python3 tests/storage-lifetime/run.py` を実行します。毎回専用の Bundle ID を発行し、開発版のコピーと両タグの清掃処理を同じ Sandbox コンテナで動かします。
- [ログにファイル名、本文、座標が残らないか調べる](../tests/logs/README.md)には、`/usr/bin/python3 tests/logs/run.py` を実行します。2 分あまりかかり、ポインタや入力先には触れません。ログ、エラーの扱い、一時ファイルの置き場所を変更したら実行します。

性能、原本、ログの `--against` と直接ドラッグの `--revision` には、作業場を導入した `dc91cc8` 以降の版を指定します。それより前の版は、その版の `tests/` で検証してください。初期のドラッグ実験や旧方式との比較は、[過去の試作を再現する手順](verification.md#過去の試作を再現する)を参照してください。

### アプリ内の更新を試す

`/usr/bin/python3 tests/updates/run.py` を実行します。[検証スクリプト](../tests/updates/run.py)は Release 版を `build/` 以下に 2 つコピーします。専用の Bundle ID と使い捨ての鍵で、手元の Mac だけに新版を配信します。GitHub への公開や配布用の秘密鍵は不要です。

1. 起動した検証版の猫に ↑ が付いたら、テスト用のファイルを 1 件置きます。件数と ↑ が並ぶことを確認します。
2. **アップデートを確認…** から更新を進めます。再起動の確認で **キャンセル** を選び、項目が残ることを確認します。
3. 再び **アップデートを確認…** を選び、今度は再起動します。起動後に手動で確認し、1.0.2 が最新版と表示されたら検証版を終了します。
4. ターミナルで Control+C を押します。スクリプトが配信を止め、更新先の署名を検証し、配信した新版と内容を比較します。

## 公開前の自動検査

[CI](../.github/workflows/ci.yml) は[手動で起動したとき](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)だけ、指定したブランチの先頭のコミットで次の 2 つを実行します。プルリクエストの作成・更新・マージ、push、GitHub Release の公開では実行しません。

```sh
gh workflow run ci.yml --ref main
gh run list --workflow ci.yml --limit 1
```

**公開するコミットで CI を成功させてから公開します。** [配布スクリプト](../scripts/release.sh)は、HEAD と同じコミットで最後に起動した CI が成功していなければ停止します。同じコミットを検査し直すことになるため、公開後には動かしません。CI で検査する DMG は同じソースから作った確認用で、公開した添付ファイルの署名や公証は別途確認します。

| チェック名 | 内容 | 失敗したとき |
|---|---|---|
| **ビルドとテスト** | `scripts/test.sh` で Debug 版をビルドし、全件を検証 | ログの末尾に失敗したファイル、行、内容が出ます。実行画面の Artifacts から `test-results-…` をダウンロードし、中の `.xcresult` を Xcode で開きます。保存期間は 14 日です |
| **DMG の検査** | `scripts/release.sh --dry-run` で Release 版と DMG を作り、`tests/dmg/run.sh` で検査 | ログに欠けている項目や一致しない項目が出ます |

macOS 27 と Xcode 27.3 のランナー（`xcode-27`）を使います。Xcode のパスは [ci.yml](../.github/workflows/ci.yml) の `DEVELOPER_DIR` に固定しています。版を上げるときは、手元で `scripts/test.sh all` が通る版に合わせます。ワークフローの権限はリポジトリの読み取りだけです。署名鍵、証明書、公証の認証情報は登録せず、DMG も公開しません。

ランナーの空きがないと、ジョブは約 15 分後に **cancelled** になり、`The job was not acquired by Runner` と表示されます。検査は実行されていないので、成功とは扱わずに **Re-run failed jobs** で実行し直します。

ランナーの画面は 1024 × 768 pt で、シェルフの位置やカードの大きさは手元の画面と変わることがあります。これらを比べるテストでは、`useRoomyScreen()` などで画面の広さを固定します。シェルフはポインタの下にある間は隠れないので、隠れるまでを調べるテストでは `moveToRoomyScreen()` でポインタも移します。処理が遅れることもあるため、製品の待ち時間は実際には待たず、`TestClock` で進めます。

ランナーにはログイン中の画面があり、ウインドウの表示、フォーカス、開閉を含む `ShelfTests` の全件を実行できます。次の項目は CI の成功に含まれません。配布前に別に確認してください。

| 確認していないこと | 確認方法 |
|---|---|
| 開閉のアニメーション。ランナーでは「視差効果を減らす」が有効なため、動きを省いた経路だけを通ります | `macvm run -- scripts/test.sh gui` と [性能の計測](../tests/performance/README.md) |
| 他のアプリとの実ドラッグ、一般クリップボードの許可画面 | [macOS や他のアプリとの動作を確かめる](#macos-や他のアプリとの動作を確かめる)の各手順 |
| Developer ID の署名と公証、ダウンロードしたアプリの初回起動 | [#90](https://github.com/keimvm/shelf-app/issues/90) |
| 写真やスキャンの文字認識。ランナーは高精度の認識モデルを読み込めないため、[FormTests](../ShelfTests/Views/FormTests.swift) の該当のテストは何も調べずに成功します | `macvm run -- scripts/test.sh FormTests` |
| GPU で描く canvas の PDF 化。ランナーでは白くなるため、[テスト](../ShelfTests/Screen/HTMLPDFTests.swift)はソフトウェアで描きます | 共有 VM か実機で canvas を使う HTML を **JavaScript を実行して PDF にする** |
| macOS 26 での起動と操作。ランナーは macOS 27 だけです | [検証記録 §61](verification.md#61-対応環境を絞る882026-12-25) の未確認の項目 |
| 応答時間とメモリ。仮想マシンの値は実機と比べられません | [性能の計測](../tests/performance/README.md) |

この 2 件を `main` の必須チェックに設定すると、プルリクエストに結果が届かずマージできなくなります。手動で実行する間は必須チェックに含めません。

## アイコンを再生成する

アプリアイコンの黒猫はシェルフと同じ [CatHead](../Shelf/Views/CatHead.swift) と [CatFur](../Shelf/Views/CatFur.swift) で描きます。背景と紙、サイズ別の配置は [make-icon.swift](../scripts/make-icon.swift) にあります。変更後は `scripts/make-icon.sh` を実行し、[AppIcon.appiconset](../Shelf/Resources/Assets.xcassets/AppIcon.appiconset) の PNG を確認します。16、32 ピクセルでは目を少し大きくし、ひげと細かな反射を省きます。

## 配布用 DMG を確認する

次のコマンドは Release 版をビルドし、確認用の `build/Okineko.dmg` を作成または置き換えます。証明書や GitHub へのログインは不要です。インストール済みのアプリは変更しません。

```sh
scripts/release.sh --dry-run
tests/dmg/run.sh
```

この DMG はアドホック署名のアプリを含みます。`--dry-run` では Apple に送信せず、GitHub にも公開しません。正式版の署名と公証は別途確認します。

[`tests/dmg/run.sh`](../tests/dmg/run.sh) は最初に [`scripts/dmg/check.sh`](../scripts/dmg/check.sh) を呼び出し、`build/Okineko.dmg` を検査します。完成品だけを確認するには `scripts/dmg/check.sh` を単独で実行します。

検査では DMG を読み取り専用で開き、配置データ、背景、`/Applications` へのリンクを調べます。アプリを一時フォルダにコピーし、次の項目を確認します。

- ビルド元とのファイルの一致、アプリ名、Bundle ID
- 署名と Hardened Runtime。権限は [Entitlements](../Shelf/Resources/Shelf.entitlements) と過不足なく一致すること
- Okineko のライセンス。[表示用の写し](../Shelf/Resources/Okineko-LICENSE.txt)が [LICENSE](../LICENSE) と一致すること
- Sparkle のライセンスと補助プロセス。版は `Package.resolved` と一致すること
- アプリの実行ファイルが `arm64` だけで、Sparkle の実行ファイルが `arm64` を含むこと

`tests/dmg/run.sh` は続いて、正常な DMG と、リンク、背景、署名、権限、アーキテクチャなどを 1 か所ずつ壊した DMG を最大 4 件ずつ並行して検査します。正常なものは通り、壊したものはそれぞれの理由で拒否されることを確かめます。この試験用の DMG だけ、作成時にパーティションマップを省きます。

続いて `build/Okineko.dmg` を Finder で開きます。[インストール案内](install.md)どおり、左に Okineko、右に Applications、間に右向きの矢印があることを確認します。確認後はコピーせずにディスクを取り出します。

[背景の Swift スクリプト](../scripts/dmg/background.swift)が日本語の手順と猫を描きます。[FinderLayout](../scripts/dmg/FinderLayout) は DMG のルートに `.DS_Store` として置く Finder の表示設定です。背景の参照先は `.background/install.png` です。配置を変更するときは[検証記録](verification.md#25-dmg-の表示とコピー2026-12-20)を参照してください。

## GitHub Releases に公開する

### 配布方式を選ぶ

**一般向けの初回リリースを 1.0 とし、以降は Developer ID 署名と Apple の公証を必須にします。** 初めて使う人が開発元を確認でき、システム設定で例外を追加せずに開けることを優先します。

| 配布対象 | 費用と管理 | 初回起動 |
|---|---|---|
| 入手元を確認できる試用者向けの 0.x | アドホック署名には Apple Developer Program の年会費が不要。配布担当がリンクに **試用版・未公証** と表示し、[警告への対処](install-ad-hoc.md)を添える | macOS が起動を止める場合がある。入手元や安全性を確認できなければ開かない |
| 一般向けの正式版 | [Apple Developer Program](https://developer.apple.com/jp/programs/enroll/) は年額 99 米ドル。現地通貨での金額は登録時に確認する。Account Holder が契約更新と [Developer ID 証明書](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)の発行・更新を担う | [Gatekeeper](https://support.apple.com/ja-jp/102445) が開発元と公証を確認する。ダウンロードしたアプリを開くかどうかの確認は残る |

個人で加入するには、居住地域で成人であること、正式な氏名と連絡先、2 ファクタ認証を有効にした Apple Account が必要です。組織で加入する場合は法人格、契約権限のある担当者、原則として D‑U‑N‑S 番号も必要です。

1.0 の候補を作る前に、管理者が加入と継続費用を承認し、契約します。配布担当が証明書の秘密鍵と公証用の認証情報を管理し、署名・公証した DMG の初回起動と旧版からの更新を確認してから正式版を公開します。条件を満たせなければ公開を延期します。どちらの配布方式でも、Sparkle は更新情報と DMG が配布元の署名どおりかを検証します。

### 更新用の署名鍵を確認する

配布用の Mac のキーチェーンに、Sparkle の署名鍵をアカウント `dev.keimvm.Shelf` で保存しています。ビルド後に次のコマンドで公開鍵だけを表示できます。[Info.plist](../Shelf/Resources/Info.plist) の `SUPublicEDKey` と照合してください。

```sh
tools=build/DerivedData.noindex/SourcePackages/artifacts/sparkle/Sparkle/bin
"$tools/generate_keys" --account dev.keimvm.Shelf -p
```

**初回公開前に秘密鍵をバックアップしてください。** [Sparkle の鍵管理](https://sparkle-project.org/documentation/)に従い、同じアカウント指定で `-x` を使い、リポジトリ外の暗号化した保管先に書き出します。別の Mac では `-f` で復元します。秘密鍵を配布物や Git に含めないでください。鍵を紛失すると、配布済みのアプリは新しい鍵で署名した更新を受け取れません。

### 公開の手順

1. Xcode の Shelf ターゲットで **Version**（`MARKETING_VERSION`）を次のリリース番号に、**Build**（`CURRENT_PROJECT_VERSION`）を前回より大きい整数にします。アプリは Build で新旧を比較します。[受け入れ基準](PRD.md#10-受け入れ基準)、全件検証（`macvm test all`）、[DMG の検査と表示・コピー](#配布用-dmg-を確認する)を確認します。
2. 配布内容に合わせて[インストール案内](install.md)と[開発版の操作例](tools.md)を更新します。[プライバシーの説明](privacy.md)は、配布するコード、Entitlements、`Info.plist`、Sparkle の版と[照合し](verification.md#54-公開用のプライバシー説明と配布版の照合952026-12-24)、未配布の変更があれば本文に反映し、版と確認日を改めます。変更をコミットして `origin` に push します。GitHub CLI（`gh`）で公開先に認証します。
3. 公開するコミットで[自動検査](#公開前の自動検査)を実行し、2 件とも成功するまで待ちます。その後にコミットを追加したら、新しいコミットで実行し直します。
4. 自動検査に通ったコミットを手元でチェックアウトします。正式版は[公証の準備](#正式版の署名と公証を準備する)を済ませ、`scripts/release.sh` を実行します。0.x の試用版を未公証で配布するときだけ `scripts/release.sh --publish-ad-hoc` を使います。
5. 公開された `Okineko.dmg` と[最新の更新情報](https://github.com/keimvm/shelf-app/releases/latest/download/appcast.xml)を確認します。[README](../README.md) のリンク、インストール手順、アイコン、更新方法を新しい配布版に合わせます。

[配布スクリプト](../scripts/release.sh)は、未コミットの変更、未 push の HEAD、CI が成功していないコミット、使用済みのバージョン、署名鍵の不一致、前回の更新情報の署名エラーを検出すると停止します。DMG を作り直し、その DMG と `appcast.xml` に署名して検証します。両方を HEAD の `v<MARKETING_VERSION>` に添付し、最新リリースに設定します。手元の `build/Okineko.dmg` はアップロードしません。

署名付きの更新情報は [Okineko v0.3.0](https://github.com/keimvm/shelf-app/releases/tag/v0.3.0)（ビルド 2）から配布しています。以降の公開には前版の署名付き `appcast.xml` が必要です。Shelf v0.2.0 の利用者には、[原本の取り違えと手動更新の案内](install.md)を旧 ZIP のリリースページ冒頭にも掲載してください。修正を含む最新の DMG を使い、旧名での修正版 ZIP は配布しません。

### 正式版の署名と公証を準備する

秘密鍵付きの **Developer ID Application** 証明書と、[Apple の公証サービス](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)の認証情報を用意します。初回は `xcrun notarytool store-credentials Shelf` でキーチェーンに認証情報を保存します。次の証明書名は `security find-identity -v -p codesigning` に表示される実際の名前に置き換えます。

```sh
export SHELF_SIGN_IDENTITY='Developer ID Application: 氏名 (チームID)'
export SHELF_NOTARY_PROFILE='Shelf'
```

引数なしの `scripts/release.sh` は Sparkle の補助プロセスから順に Developer ID で署名し、アプリのライブラリ検証の例外を外します。署名した DMG を Apple に送り、公証チケットの添付と検証後に Sparkle で署名します。いずれかに失敗したら公開を中止します。未公証版には切り替えません。
