# 明示的なペーストの検証（#9）

製品の `ShelfPanel` を使う検証用の `Paste` と、コピー元とキー入力先を兼ねる `Source` を別の Bundle ID で起動する。製品の起動、権限の追加、設定の変更は不要。結果と N3 案は[検証記録 §13](../../docs/verification.md#13-明示的なペースト92026-12-19)に記す。

## 専用ボードの自動テスト

リポジトリのルートで `spikes/paste/build.sh` を実行する。両アプリのビルドと署名を確認し、同一プロセスの `Paste test` と、別プロセスの Source と Paste による `exchange` を実行する。どちらも専用ボードを使い、ウインドウは表示しない。

`failures=0`、`sandbox=true`、`PASS no-outside-reads` と 7 種類の `PASS exchange` を確認する。`outside-control=1` は計測器の確認用に、空の専用ボードをペースト操作の外から 1 回読んだ結果。通常の集計には含めない。

## 一般クリップボードでの実機確認

**Source のサンプルボタンと Paste の「本文をコピー」は一般クリップボードを上書きする。** 以前の内容は保存・復元しない。検証用の環境で行う。確認中にほかのデータをコピーしない。両アプリのログは標準出力に出る。

1. `spikes/paste/build/Source.app/Contents/MacOS/Source` を起動する。**text** を押し、`written=true` を確認する。英字キーを 1 回押し、`keys` が増えることを確認する。
2. Source を前面に保ったまま、別プロセスで `spikes/paste/build/Paste.app/Contents/MacOS/Paste panel` を起動する。両アプリの `button` 行は主画面左上を原点とするボタン中央の座標を示す。
3. ペーストせずにパネル上でマウスを動かす。表示から 60 秒以上経ち、ログに `checkpoint` が出るまで待つ。`moves` が正、`attempts=0 queries=0 outside=0` であることを確認する。問い合わせが 1 回でもあれば不合格。移動を検出できなければ再測定する。
4. **ペースト** を押す。許可表示が出たら、直前の `query`、表示内容、選んだ操作を記録する。結果が出たらほかをクリックせず、英字キーを 1 回押す。Paste の `before-paste`、`result`、0.3 秒後の `after-paste` で `front=dev.keimvm.ShelfPaste.Source` と `key=false` を確認し、Source の `keys` が 1 増えることを確かめる。
5. 同じ内容で再試行する。次に Source の **web**、**empty**、**unsupported**、**mixed**、**promise**、**missing** を順に押し、その都度手順 4 を繰り返す。許可、拒否、キャンセルは OS が提示した条件ごとに試す。表示されない選択肢は未確認とする。
6. Paste の **例文を選択**、**本文をコピー** を順に押す。`copied=true` でも `queries` が増えず、`outside=0` を保つことを確認する。両アプリをそれぞれ **終了** で閉じる。

合格条件は **text** と **web** だけで `accepted` が 1 増えること。試作は [Samples.swift](Samples.swift) の値と照合し、一致しない値を保持しない。`result=none` だけでは拒否と空を区別できない。

**mixed** はアプリに同梱した試料のファイル URL、**missing** は存在しないファイルの URL を例文と同じ項目に載せる。**promise** は File Promise の型と例文を載せる。Source の `fileType` と Paste の `fileType board`、`item` を比較する。macOS 27.3 の一般ボードでは **missing** が文章として追加された。専用ボードの成功だけで実装に進めない。
