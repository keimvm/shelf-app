# HTML の転送と終了を検証する

リポジトリのルートで実行する。`operation=1` はコピーの受け付けを示す。転送の成否は保存先に届いた内容で判定する。

| 確認したいこと | 使う試験 |
|---|---|
| 製品の転送処理で Finder に同じ内容が届くか | [Finder に渡す](#finder-に渡す) |
| 再変換や終了で転送内容が変わらないか | [書き込みを遅らせる](#再変換後に最初のファイルを受け取る) |
| 受け取り先が書き込みを要求しない場合に終了できるか | [未開始の転送を取り消す](#要求が来ないときに終了する) |
| 既存ファイルの保護や転送の取り消しを自動で調べる | `scripts/test.sh ResultTransfersTests` |
| 転送中に終了を選んだときの確認画面と終了の時点 | `macvm test AppTerminationTests` |
| テキストを選択して HTML を作る操作も含める | [専用ボードでの通し試験](../integration/README.md) |

[検証記録 §14.7](../../docs/verification.md#147-変換結果の転送と終了確認132026-12-20)に製品の転送と終了、[§14.8](../../docs/verification.md#148-finder-の一覧から保存先を選ぶ2026-12-20)に Finder の保存先を使った結果がある。

`tests/result-lifetime/run.sh build` でビルドと署名だけを確認できる。`scripts/test.sh` の通常の検証にも含まれる。ビルドの入力が同じなら `build/` の実行ファイルをコピーし、毎回別の Bundle ID で署名して専用コンテナを使う。製品アプリは起動しない。

## 製品の転送処理と終了確認を試す

`product` と `product-delayed` は製品の `ResultTransfers` と `AppTermination` を使う。ドラッグを始めるパネルは検証用。

### Finder に渡す

転送処理だけを変更したときは `scripts/test.sh ResultTransfersTests` で同じ HTML の 10 回の書き込みや、取り消し・失敗時の挙動を確認できる。Finder との受け渡しも確かめるときは、リポジトリのルートで次を実行する。

```sh
tests/result-lifetime/run.sh finder
```

1. Finder に開いた一覧で、パネルの **index.html** を **Drop-1** フォルダの名前にドロップする。フォルダは開かない。
2. パネルの **終了** を押す。送信側が終了すると、スクリプトがコピーの受け付け件数と未完了の転送がないことを確認し、保存済みの各ファイルの SHA-256 を最初の生成結果と照合する。`PASS Finder 1 件` が成功の印。
3. 検証用の Finder タブを閉じる。コピーと `sender.log` は今回の `tests/result-lifetime/build/run.XXXXXXXX/` に残る。

連続した実ドラッグを検証する場合は `tests/result-lifetime/run.sh finder 10` を使う。同じ一覧の **Drop-1** から **Drop-10** に 1 回ずつ渡し、最後に一度だけ終了する。再変換した場合や 1 件でも内容が異なる場合は失敗する。

### 再変換後に最初のファイルを受け取る

1. リポジトリのルートで `tests/result-lifetime/run.sh receive` を実行する。
2. 別のターミナルで `tests/result-lifetime/run.sh product-delayed` を実行する。
3. **index.html** を左上の「ファイルを受信」へドラッグする。送信側は書き込みキューを 20 秒間止め、ドロップ直後にページ 2 を生成して終了を要求する。
4. **待つ**を押す。転送が終わって送信側が終了したら、受信側の `received` 行にあるファイルを `shasum -a 256` で調べる。送信側の `created=product#1` と一致し、`product#2` とは異なることを確認する。
5. 受信側を Control-C で停止する。受け取ったファイルはログに示した検証用フォルダに残る。

### 要求が来ないときに終了する

1. `tests/result-lifetime/run.sh accept-only` と `tests/result-lifetime/run.sh product` を別々のターミナルで実行する。
2. **index.html** を「書き込み要求なし」へドラッグする。送信側で**終了**を押し、未開始が 1 件のまま**終了をやめる**を押す。
3. 再び**終了**を押し、**待つ**を選ぶ。**未開始分を取り消して終了**を押すと、送信側は未開始・書き込み中とも 0 件で終了する。受信側を Control-C で停止する。
