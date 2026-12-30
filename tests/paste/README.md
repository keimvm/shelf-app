# ペースト時に受信側から見える形式を調べる

コピー元の `Source` と受信側の `Paste` を別の Bundle ID で動かす。`Paste` は製品の `ShelfPanel` と試作用の [Probe](Probe.swift) を使う。製品の起動、権限の追加、設定の変更は不要。

[試作の観測結果 §13](../../docs/verification.md#13-明示的なペースト92026-12-19)と[製品の専用ボード試験 §20](../../docs/verification.md#20-シェルフのペースト122026-12-20)を区別する。製品の受け入れ条件は [PRD §5.2](../../docs/PRD.md#52-ペーストの受け入れ条件)に従う。

## 専用ボードの自動テスト

リポジトリのルートで次を実行する。一般クリップボードは使わない。

```sh
tests/paste/build.sh
```

スクリプトは両アプリをビルドし、署名を検証する。Source だけをビルドするときは `tests/paste/build.sh Source` を使う。続いて同一プロセスの `Paste test` と、別プロセスの Source と Paste による `exchange` を実行する。どちらも専用ボードを使い、ウインドウは表示しない。

`exchange` は両アプリの Sandbox を確認し、[製品のペースト処理](../../Shelf/Items/InboundReader.swift)で実際に受け取る。テキスト、Web URL、画像は保存したファイルを読み返し、ほかの試料は拒否理由と保存先が作られていないことを照合する。値を返さない提供元だけは起動中である必要があるため、`Paste test` で調べる。ログの `product=true` は製品の結果が期待どおりだったことを示す。`queries` や `outside` は試作の Probe が行った問い合わせだけを数える。

`failures=0`、`sandbox=true`、`PASS no-outside-reads` と 11 種類の `PASS exchange` を確認する。下表の混在試料ではすべて `accepted=0`、`outside=0` になる。`outside-control=1` は計測器の確認用に、空の専用ボードをペースト操作の外から 1 回読んだ結果。通常の集計には含めない。

## 一般クリップボードでの実機確認

製品の通し操作は[専用の Mac での検証](../clipboard/README.md)で自動的に確かめる。ここでは試作のパネルを手で操作する。

**Source のサンプルボタンと Paste の「本文をコピー」は一般クリップボードを上書きする。** 以前の内容は保存・復元しない。検証用の環境で行う。確認中にほかのデータをコピーしない。両アプリのログは標準出力に出る。

1. `tests/paste/build/Source.app/Contents/MacOS/Source` を起動する。別のターミナルで `tests/paste/build/Paste.app/Contents/MacOS/Paste panel` を起動する。両アプリの `button` 行は主画面左上を原点とするボタン中央の座標を示す。
2. Source の **text** を押し、`written=true` を確認する。英字キーを 1 回押し、`keys` が増えることを確認する。以降は Source を前面に保つ。
3. ペーストせずにパネル上でマウスを動かす。表示から 60 秒以上経ち、ログに `checkpoint` が出るまで待つ。`moves` が正、`attempts=0 queries=0 outside=0` であることを確認する。問い合わせが 1 回でもあれば不合格。移動を検出できなければ再測定する。
4. Paste の **例文を選択** をオンにして、**ペースト** を押す。許可表示が出たら、直前のログ、表示内容、選んだ操作を記録する。結果が出たらほかをクリックせず、英字キーを 1 回押す。Paste の `before-paste`、`result`、0.3 秒後の `after-paste` で `front=dev.keimvm.ShelfPaste.Source` と `key=false` を確認し、Source の `keys` が 1 増えることを確かめる。
5. 同じ内容で再試行する。次に Source の **web**、**empty**、**unsupported**、下表の混在試料を順に押す。毎回 `written=true` と `selected=true` を確認する。**例文を選択** は押すたびに切り替わるので、オンのまま **ペースト** 以降の操作を繰り返す。許可、拒否、キャンセルは OS が提示した条件ごとに試す。表示されない選択肢は未確認とする。
6. **本文をコピー** を押す。`copied=true` でも `queries` が増えず、`outside=0` を保つことを確認する。両アプリをそれぞれ **終了** で閉じる。

**text** と **web** は読み取りが許可されれば `accepted` が 1 増え、**empty** と **unsupported** では増えない。混在試料は下記のとおり、受信側で見える形式で判定する。試作は [Samples.swift](Samples.swift) の値と照合し、一致しない値を保持しない。`result=none` だけでは拒否と空を区別できない。

## 許可表示と本文の取得失敗を区別する

**ペースト** を押したときだけ、読み取り前後の [accessBehavior](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum) を `accessBefore` と `accessAfter` に記録する。0 は既定、1 は確認、2 は常に許可、3 は常に拒否。設定値だけでは今回の操作を許可・拒否したか判定できない。確認画面が出た場合は選択肢ごとに同じ試料をコピーし直し、次の点を調べる。

- 許可した **text** では `result=text` となり、`accepted` が 1 増える。
- 拒否・キャンセルしたときは `result=none` となり、`accepted` は変わらない。
- いずれも `selected=true copyEnabled=true` を保ち、次のキーを Source が受け取る。

**本文を取得できない場合の対照試験**では、例文を選択したまま **text**、**noValue**、コピーし直さずに再試行、**web**、**text** の順にペーストする。初期件数が 0 なら `accepted` は順に 1、1、1、2、3 になる。

**noValue** は Source が文字列の型だけを提示し、本文の要求には応じない。Source の `provider requestedString=true supplied=false` と Paste の `paste string=nil` を照合する。OS の拒否・キャンセルの証拠には使えない。提供元のプロセスが必要なため、専用ボードでは `Paste test` で試す。`exchange` は Source が先に終了する。

## 混在試料の比較

| Source のボタン | 1 項目目 | 2 項目目 |
|---|---|---|
| **mixed** | 同梱の `sample.txt` のファイル URL と例文 | なし |
| **promise** | File Promise の型と例文 | なし |
| **missing** | 存在しないファイルの URL と例文 | なし |
| **sibling** | `sample.txt` と同じフォルダに存在しない `missing.txt` の URL と例文 | なし |
| **missingWeb** | **missing** のファイル URL と **web** の Web URL・ラベル | なし |
| **separate** | 例文 | **missing** のファイル URL |

Source の `source sample` 行の `fileType` は書き込み前の試料に `.fileURL` があるかを示す。書き込み直後の `source readback` 行と、ペースト時の `paste` 行を比較する。`items` は項目数、`board` はボード全体、`item` は先頭から順に各項目の `.fileURL` の有無を示す。本文と URL の値は記録しない。

**separate** では、専用ボードの両方の行に `board=true item=false,true items=2` と出る。Paste は一覧、各項目の型、ボードの型を計 4 回問い合わせ、値を読まずに拒否する。

一般クリップボードでも、複数項目、ファイル URL 型、File Promise 型のいずれかが受信側に見えたら、値を読まずに拒否する。`accepted` が増えたら不合格。`fileType` は File Promise 型の有無を示さないので、**promise** では `result=none` と値の問い合わせがないことも確認する。

たとえば **separate** が次のようにテキスト 1 件として届いた場合は、`result=text` で `accepted` が 1 増えれば合格。[macOS 27.3 での記録](../../docs/verification.md#135-コピー元と受信側で見えるファイル-url-の違い9)では **missing** と **sibling** も同じ条件になった。**missingWeb** で Web URL とラベルだけが 1 項目に残った場合は `result=web` を期待する。

```text
source readback fileType board=true item=false,true items=2
paste fileType board=false item=false items=1 string=true
```
