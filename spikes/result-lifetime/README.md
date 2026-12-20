# HTML の転送と終了を検証する

コマンドは `6490eb0` を含む Git リポジトリのルートで実行する。`operation=1` はコピーの受け付けを示す。転送の成否は保存先に届いた内容で判定する。

| 確認したいこと | 使う試験 |
|---|---|
| 製品の転送処理で Finder に同じ内容が届くか | [Finder に渡す](#finder-に渡す) |
| 再変換や終了で転送内容が変わらないか | [書き込みを遅らせる](#再変換後に最初のファイルを受け取る) |
| 受け取り先が書き込みを要求しない場合に終了できるか | [未開始の転送を取り消す](#要求が来ないときに終了する) |
| 既存ファイルの保護や旧方式の清掃を自動で調べる | [自動検証](#自動検証) |
| テキストを選択して HTML を作る操作も含める | [専用ボードでの通し試験](../integration/README.md) |

[検証記録 §14.7](../../docs/verification.md#147-変換結果の転送と終了確認132026-12-20)に製品の転送と終了、[§14.8](../../docs/verification.md#148-finder-の一覧から保存先を選ぶ2026-12-20)に Finder の保存先を使った結果がある。

ビルドの入力が同じなら `build/` の実行ファイルをコピーし、毎回別の Bundle ID で署名して専用コンテナを使う。製品アプリは起動しない。

## 製品の転送処理と終了確認を試す

`product` と `product-delayed` は製品の `ResultTransfers` と `ResultTermination` を使う。ドラッグを始めるパネルは検証用。以降の `promise`、`early`、`delayed` は比較用に残した以前の試作。

### Finder に渡す

転送処理だけを変更したときは `scripts/test.sh ResultTransfersTests` で同じ HTML の 10 回の書き込みや、取り消し・失敗時の挙動を確認できる。Finder との受け渡しも確かめるときは、リポジトリのルートで次を実行する。

```sh
spikes/result-lifetime/run.sh finder
```

1. Finder に開いた一覧で、パネルの **index.html** を **Drop-1** フォルダの名前にドロップする。フォルダは開かない。
2. パネルの **終了** を押す。送信側が終了すると、スクリプトがコピーの受け付け件数と未完了の転送がないことを確認し、保存済みの各ファイルの SHA-256 を最初の生成結果と照合する。`PASS Finder 1 件` が成功の印。
3. 検証用の Finder タブを閉じる。コピーと `sender.log` は今回の `spikes/result-lifetime/build/run.XXXXXXXX/` に残る。

連続した実ドラッグを検証する場合は `spikes/result-lifetime/run.sh finder 10` を使う。同じ一覧の **Drop-1** から **Drop-10** に 1 回ずつ渡し、最後に一度だけ終了する。再変換した場合や 1 件でも内容が異なる場合は失敗する。

### 再変換後に最初のファイルを受け取る

1. リポジトリのルートで `spikes/result-lifetime/run.sh receive` を実行する。
2. 別のターミナルで `spikes/result-lifetime/run.sh product-delayed` を実行する。
3. **index.html** を左上の「ファイルを受信」へドラッグする。送信側は書き込みキューを 20 秒間止め、ドロップ直後にページ 2 を生成して終了を要求する。
4. **待つ**を押す。転送が終わって送信側が終了したら、受信側の `received` 行にあるファイルを `shasum -a 256` で調べる。送信側の `created=product#1` と一致し、`product#2` とは異なることを確認する。
5. 受信側を Control-C で停止する。受け取ったファイルはログに示した検証用フォルダに残る。

### 要求が来ないときに終了する

1. `spikes/result-lifetime/run.sh accept-only` と `spikes/result-lifetime/run.sh product` を別々のターミナルで実行する。
2. **index.html** を「書き込み要求なし」へドラッグする。送信側で**終了**を押し、未開始が 1 件のまま**終了をやめる**を押す。
3. 再び**終了**を押し、**待つ**を選ぶ。**未開始分を取り消して終了**を押すと、送信側は未開始・書き込み中とも 0 件で終了する。受信側を Control-C で停止する。

## 以前の File Promise の試作で Safari と Finder に渡す

1. リポジトリのルートで `spikes/result-lifetime/run.sh promise` を実行する。パネルには検証用の HTML が 1 件ある。`created` 行に生成番号、バイト数、SHA-256 が出る。
2. **index.html** を Safari の検証用タブの本文へドラッグする。ページの番号と `Loaded` 時刻を控える。
3. パネルから同じ結果を Finder の空の検証フォルダにドラッグする。繰り返すときは毎回別の空フォルダを使う。Finder に渡したコピーは試作の終了後も残る。
4. **再変換**を押す。最初のドロップから 30 秒以上経ってから Safari で再読み込みする。**終了**を押し、もう一度再読み込みする。ページの番号は 1 のままで、時刻だけが更新されるかを見る。
5. Finder の各コピーを `shasum -a 256` で確認し、最初の `created` と比べる。送信元ではログの先頭に示した検証用パスにファイルがないことを確認する。

`end` はドラッグの終了、`request` は書き込み要求、`wrote` は作成したファイルの全バイトが元のデータと一致したことを示す。

### ドラッグ終了直後に終了する

`spikes/result-lifetime/run.sh early` を実行し、Safari に 1 回ドラッグする。試作はドラッグがコピーで終わった時点で終了を要求し、受け取り先への書き込みを 4 秒遅らせる。`waiting for writes` の後に `wrote #1`、`quit` の順で出るか確認する。試作の終了後、Safari でページ 1 を再読み込みする。

### 書き込み中に再変換して終了する

`spikes/result-lifetime/run.sh delayed` でパネルを開き、Safari または Finder に 1 回ドラッグする。試作は書き込み要求を受けると再変換と終了を要求し、書き込みを 6 秒遅らせる。次の順序を確認する。

```text
request #1
created=promise#2
waiting for writes
wrote #1
quit
```

終了後に Safari でページ 1 を再読み込みするか、Finder のコピーをページ 1 の SHA-256 と照合する。

### 書き込みを依頼しない受け取り先を試す

1. ターミナルを 2 つ開く。片方で `spikes/result-lifetime/run.sh accept-only` を、もう片方で `spikes/result-lifetime/run.sh early` を実行する。
2. **index.html** を「ここにドロップ」と書かれたパネルへドラッグする。受信側には `accepted without requesting a file` が出る。
3. 送信側で `operation=1` の後に `request` と `wrote` がなく、10 秒後に `INCONCLUSIVE quit cancelled pending=1` が出ることを確認する。**再変換**を押し、番号が 2 になることを確認する。
4. この試験は未完了のまま残るため、両方のターミナルで Control-C を押して試作を停止する。

[Safari・Finder での結果と保留条件](../../docs/verification.md#145-受け取り先にだけ-html-を作る13142026-12-20)も参照。

## 自動検証

検証記録の基準コミット `6490eb0` を含むリポジトリのルートで `spikes/result-lifetime/run.sh` を実行する。スクリプトは当時の製品コード、受信テスト用のコードと Entitlements を `build/` 内に展開する。`current` と `compare` は別々の一時フォルダで並列に実行し、それぞれ 32 秒待つ。両方の終了後にログを順に表示する。

- `PASS destinations` は File Promise 用の書き込み処理を直接呼び、別フォルダの 10 件が元の内容と一致した印。既存ファイルとシンボリックリンクは上書きできないことも調べる。アプリ間の受け渡しは上の手順で確認する。
- `PASS current` は `6490eb0` の直接取り出しで 30 秒後の削除を再現した印。削除後も開いていたハンドルからは読めるが、同じ URL は開き直せない。
- `PASS compare` は保持案ごとの件数、バイト列、清掃対象が予想と一致した印。利用終了の通知は試験用の受信側だけが送る。
- `PASS recover` は異常終了を模した終了コード 86 の後、別プロセスが未提供の 1 件だけを回収した印。測定後はこの試験で作った一時フォルダを削除する。

## 以前の試作で送信元の URL を渡す

`spikes/result-lifetime/run.sh drag` でパネルを表示し、[検証記録 §14.4](../../docs/verification.md#144-ドラッグで再検証する手順) に沿って Safari での再読み込みと Finder へのコピーを確認する。

**ドラッグを開始したファイルは中止しても終了後に残る。** ログの `created` が保存場所。ドラッグ終了時の `operation` だけでは、受信側が今後もその URL を開くか判断できない。
