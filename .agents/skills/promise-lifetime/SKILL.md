---
name: promise-lifetime
description: Okineko の File Promise で2件を受信するとき、片方の後始末でもう片方の保存先やファイルが消えないかを全数検証する。受信完了・失敗の処理、項目の削除や一括クリア、一時フォルダの掃除を変更するときに使う。
---

# File Promise の受信先を守る

受信待ちの間は保存先を残し、受信したファイルはユーザーが外して取り消せなくなるまで保持する。受信に失敗した場合も、書き手を確認できないファイルは残す。先に届いた項目の後始末でこの条件を破ると、次のファイルを保存できなくなったり、届いたファイルを失ったりする。[PRD](../../../docs/PRD.md) の F5・F7・F9・F14 と §7.4 を参照。

## 実行

リポジトリのルートで次を実行する。

```sh
scripts/test.sh promises
```

`promises` は単独で指定する。通常テストと全件テストにもこの検証が含まれる。受信件数や失敗の表示も変えた場合は、[対象スイートの確認](../okineko-checks/SKILL.md)に従い `FilePromiseTests` と `PromisePresentationTests` を共有 VM で実行する。

macOS と Xcode が必要。確認環境は macOS 27.3、Xcode 27.3（27C47）、Apple Swift 6.4.4、Swift 6 モード。[check.sh](scripts/check.sh) が製品の Swift ソース、[模擬受信オブジェクト](../../../ShelfTests/Support/DeferredPromiseReceiver.swift)、[検証コード](scripts/PromiseLifetime.swift) を一緒にコンパイルする。入力が同じなら `build/promise-lifetime/` の実行ファイルを再利用する。毎回、各操作列を独立した一時ディレクトリで実行する。アプリの起動や実データは不要。

## 検証の範囲

- 空のシェルフに A・B の2件を一度にドロップする。受信オブジェクトが1個で2件を扱う場合と、2個で1件ずつ扱う場合を調べる。
- 各ファイルは「書き込み→成功」「書き込み→失敗」「書き込まず失敗」のいずれか。両方の結果が確定するまで、これらの全順序を列挙する。成功した項目があれば、個別に外す・空にする操作も選べる。外した後は、取り消しと取り消し期限の到来をそれぞれ 1 回まで挟む。操作なしを含め各218通り、計436通り。
- 結果の通知が続く各26通りは、メインアクターが処理を始める前に2件とも届ける場合も試す。追加の52通りでは、2件分の待ち件数が1回の通知で更新されることを確かめる。2件の間には操作も観測も挟まない。
- 書き込みの前後、メインアクターでの通知処理の前後、同期的な削除の前後に操作を挟める。各操作後に、受信待ちの保存先がディレクトリとして存在すること、保護対象と取り消せるファイルの内容、一覧の順序、取り消せなくなったファイルが消えたことを確認する。失敗通知の URL は未規定なので受信フォルダを渡す。
- 提供元は `ShelfTests/Items/FilePromiseTests.swift` と共通の `DeferredPromiseReceiver` で制御する。実アプリ間のドラッグ、OS の通知順の保証、操作途中の並行 I/O、複数ドロップ、同名ファイル、3件以上、取り消しと取り出し後のタイマー自体、終了時の掃除は範囲外。期限の到来は `finishRemoval` の呼び出しで再現する。

## 結果の読み方

- `488 schedules, 0 failed` と終了値 0 で、この範囲を通過したと判断する。
- 失敗が1件以上なら終了値 1。各行は最初に条件を破るまでの操作。異なる操作列が同じ途中経過で失敗する場合は1行にまとめる。出力の順に、呼び出し元からその操作が可能か、受信先やファイルをどこで消したかを追う。
- `Check incomplete`（終了値 2）、ビルド失敗、結果が出ない場合は未検証。受信登録、通知ごとの待ち件数、一覧、実行環境を確認し、検証側の前提が変わったのか製品の挙動が変わったのかを切り分ける。

修正前は24通りで失敗した。たとえば A が届き、B が書き込む前に A を外すと、`discard` が空の受信フォルダも消していた。取り消しの期限が来たら A のファイルを消し、B の受信先は残すのが正しい。ドロップ間の独立性と受信終了後の掃除は `ShelfTests/Items/FilePromiseTests.swift` でも確認する。

## 変更に追従する

同期コミットは `3ad6e67c32838b428fc6d8d6b00a43a749b08e0e`。この時点からの差分と作業中の変更を、次の対応関係で確認する。

| 操作 | 対応する実装 |
|---|---|
| 受信開始・書き込み先・結果通知 | `Shelf/Items/InboundReader.swift` の `receivePromises`・`finishDeliveries`、`Shelf/Items/PromiseStatus.swift` の `pending`・`finishFile`、`Shelf/Items/TemporaryStorage.swift` の `makeFolder`・`receivingFolders`・`finishReceiving` |
| 一覧への追加・削除・取り消し | `Shelf/Items/Shelf.swift` の `append`・`removeForUndo`・`restore`、`Shelf/Items/ShelfItem.swift` の `generated`・`id`・`url` |
| 個別に外す・空にする・取り消す・期限が来る・空フォルダの掃除 | `Shelf/Cats/Cat.swift` の `remove`・`clear`・`undoRemoval`・`finishRemoval`、`TemporaryStorage.discard`・`discardEmptyFolder` |
| 操作が可能かの照合 | `Shelf/Views/ShelfViewController.swift` の `loadView`、`Shelf/Views/ShelfMenus.swift` の `menu`、`Shelf/Views/ShelfFooter.swift` の `show`、`ShelfController.connect` のコールバック配線。画面操作自体は実行しない |

通知や削除のタイミング、操作の可否が変わったら列挙と観測点を更新する。仕様の意図的な変更には根拠を残す。実行可能な反例は製品の問題として報告し、許可なく製品を直したり検証を緩めたりしない。

検出力は一時コピーの `finishDeliveries` に次の変更を1つずつ入れて確認する。

- `reception.remainingFileCount == 0` を `>= 0` に変える。A の失敗通知だけで B の保存先が消える手順が加わる。
- 失敗処理で受信先の `A` を削除する。A の書き込み後に失敗したときや、B の失敗時に A が消える手順を検出する。

コピーを捨てて元の結果に戻ることを確認する。対象コミットの実装と検証の対応を確認し、再実行してから同期コミットを進める。追従が滞った場合は `/maintain-formal-verification-skill` を使う。
