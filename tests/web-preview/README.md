# HTML のクイックルックと PDF 作成を Finder と Safari で確認する

対象の作業ツリーで次を実行します。共有 VM 専用です。

```sh
macvm run -- /usr/bin/python3 tests/web-preview/run.py
```

[run.py](run.py) は使い捨てのプロジェクトに XCUITest を追加し、専用の Bundle ID でビルドします。Xcode がテスト対象にディスク全体を読める例外を付ける場合があります。そのままでは単独で置いた HTML から隣の画像も読めるため、テスト用コピーからこの例外だけを取り除き、Sandbox と外向き通信の権限を確認してから起動します。

[PreviewUITests.swift](PreviewUITests.swift) が Finder で選んだ HTML をシェルフにドラッグします。スペースキーでの表示、許可のキャンセル、許可後の再表示、矢印キーでのテキストとの切り替え、ページ内の移動、再起動、設定からの取り消しを順に調べます。フォルダの許可前と許可後にプレビューを閉じて **PDF にする** を押し、`Report.pdf` ができても Finder が前面に残ることを確かめます。

**JavaScript を実行して PDF にする** が初期状態で表示されないことを確認します。HTML を選んだまま **設定…** → **渡す形** で表示をオンにします。XCUITest はメニューの操作時に Okineko をアクティブにするため、設定を閉じたら Finder を前面に戻し、通常のボタンと実行ボタンの両方で PDF を作ります。再起動後も実行ボタンが表示されることを確認します。最後に素材のフォルダもシェルフに置いて、目のボタンで HTML を再表示し、リンクを押して Safari が前面に出ることを確かめます。

ゲスト内の `127.0.0.1` に 2 つのポートを用意します。画像、CSS、フレーム、スクリプト、HTTP と HTTPS の先行接続、`fetch`、`sendBeacon`、ポップアップ、自動転送、リンクの `ping` 用のポートは TCP 接続が 1 回でもあれば失敗です。ブラウザ用のポートでは、クリック操作を始める前に接続がないこと、リンク先が 1 回だけリクエストされたこと、`[]`、`|`、`%` や空白を含むクエリが正しく届いたことを確かめます。試料には外部の Web サーバーや DNS を使いません。

原本の内容と更新時刻も照合し、成功時は最後に `PASS` が出ます。macvm が回収した `screens` の画像とアクセシビリティの記録を照合してください。ファイル名は同じ場所の `manifest.json` で確認できます。本文の色、画像、フォルダ選択画面の初期位置、通常のクイックルックの描画は画像で判断します。`pdf-before` と `pdf-after` では PDF の縮小表示と関連ファイルの案内を比べます。`pdf-script` ではローカルのスクリプトで背景が薄緑からオレンジに変わることを確かめます。保存先に書き出した PDF の文字と色は [HTMLPDFTests](../../ShelfTests/Screen/HTMLPDFTests.swift) で照合します。

ファイルの照合や上限、応答の遅れ、HTML 以外の形式は [WebPreviewFileTests](../../ShelfTests/Items/WebPreviewFileTests.swift) と [WebPreviewTests](../../ShelfTests/Screen/WebPreviewTests.swift) で検証します。観測した結果は検証記録の[クイックルック §74](../../docs/verification.md#74-html-と-svg-のクイックルック2026-12-28)、[通常の PDF §76](../../docs/verification.md#76-html-の-pdf-化2026-12-28)、[JavaScript で描いた PDF §77](../../docs/verification.md#77-javascript-で描いたページの-pdf-化2026-12-28)にあります。
