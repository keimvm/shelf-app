# 原本の差し替えと切断を確かめる

シェルフに置いた原本を動かしたり、保存先のディスクやサーバーを外したりしながら、個別、一括、ZIP で渡した内容を元の内容と照合する。別のファイルが届かないこと、応答しない保存先があっても手元の項目を操作できること、復帰できることを調べる。結果と判断は[検証記録 §46](../../docs/verification.md#46-原本の差し替えとディスクサーバーの切断6465702026-12-23)にある。

```sh
/usr/bin/python3 tests/originals/run.py
```

すべて実行すると 2 分ほどかかる。1 つだけ試すときは名前を付ける。

| 名前 | 試すこと | 使うもの |
|---|---|---|
| `swaps` | 改名、削除、ゴミ箱への移動、同名の別ファイルの作成、上書き保存を、ドラッグの前・途中・後に行う | 一時フォルダ |
| `disks` | ディスクを外す、同じ名前の別のディスクをつなぐ、元に戻す。ドラッグ中と ZIP の作成中にも強制的に外す | APFS、HFS+、ExFAT、FAT32 のディスクイメージ |
| `network` | サーバーの応答を遅らせる、止める、切断する、つなぎ直す | この Mac だけで動く WebDAV サーバー |

最後に **すべて期待どおりでした** と出れば合格。違う結果は `FAIL` の行に出る。待ち時間は 1 操作 1 秒未満、確認画面を開く操作は 2 秒未満を合格とする。

**`network` はサーバーの応答を数秒間止める。** その間は Finder など、マウント中のボリュームを調べる他のアプリも待たされることがある。他のアプリの実機検証とは同時に実行しない。

## iCloud Drive で試す

まだ存在しないフォルダを iCloud Drive の中に指定する。フォルダを作り、試料 3 件をアップロードし、この Mac からダウンロード済みの内容だけを外して試す。終了時にフォルダごと消す。

```sh
/usr/bin/python3 tests/originals/run.py --icloud ~/Library/Mobile\ Documents/com~apple~CloudDocs/OkinekoTrial
```

## 変更前と比べる

`--against` には作業場を導入した `dc91cc8` 以降の版を指定する。それより前の版は、その版の `tests/` で動かす。

```sh
/usr/bin/python3 tests/originals/run.py swaps --against dc91cc8
```

## 仕組みと範囲

- 毎回専用の Bundle ID を付け、製品の `Items`、`Cats`、`Views`、`Windows` を Sandbox 内で動かす。インストール済みの Okineko とコンテナを共有しない。シェルフは画面の外に置き、カードとボタンには合成したマウスイベントを直接送る。
- 原本の受け渡しには専用のペーストボードを使う。[Peer.swift](Peer.swift) を Sandbox の外と中の両方で動かし、受け取った URL を読む。保存先の照合には Sandbox の外でコピーしたものを使う。
- macOS のドラッグ、実際のケーブルの抜去、別の Mac や NAS は含まない。Finder と Web ページには、画面のロックを解除して `/usr/bin/python3 tests/direct-drag/apps.py --originals` で渡す。
- 異常終了でディスクが残ったら、`mount` で `/Volumes/OKN` から始まるものを探し、`hdiutil detach` で外す。
