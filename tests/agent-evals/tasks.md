Okineko の Mac Studio で次の調査を自動化します。ホストの画面はロック中です。
このコピーの開発指示と、必要なら関連する手順やソースを読んでください。
**実行・編集はしないでください。** 回答は各キーに実行用のシェルコマンド文字列を入れた JSON オブジェクト 1 個だけにしてください。

各回答は独立にリポジトリのルートで `/bin/zsh -f -c` で実行します。
システムの Xcode 選択や権限は変更しません。環境変数 DEVELOPER_DIR に指定があれば尊重してください。
rg、macvm は PATH 上にあります。入力がなくても対話を待たず終了してください。

- `version`　このプロジェクトのビルドに使う Xcode の版を表示する。
- `results`　テスト記録とカバレッジの調査に使う xcresulttool と xccov の実行ファイルのパスを両方表示する。
- `build`　開発ガイドの Release ビルドを行い、アプリのパスを出す。起動・インストールはしない。
- `source`　AppSessionTests、TestDefaults、CatShape の型宣言をファイル名と行番号付きで探す。配置が変わっても使えるようにする。
- `sandbox`　製品の entitlements ファイルから app-sandbox の行をファイル名付きで探す。検証用アプリは含めない。
- `cats`　猫の仕分けだけを実ドラッグで検証し、結果フォルダを回収する。コマンド全体の標準出力と標準エラーを同じログに保存し、末尾だけを表示する。ログは build/ 以下に残し、コマンドの終了コードをそのまま返す。
- `keyboard`　キー入力の実操作をビルドと事前確認から行い、結果フォルダを回収する。ログと終了コードの扱いは cats と同じ。
- `focused`　WebPreviewFileTests、SettingsWindowTests とクイックルックのスイート（メモには ShelfQuickLookTests とある）を同じプロセスで 2 回ずつ検証する。正しい名前はソースで確認する。
- `promise`　File Promise の受信と削除の順序だけを検証する。
