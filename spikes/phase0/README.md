# Sandbox 内でドラッグとパネル表示を確かめる

[検証記録の U1〜U4](../../docs/verification.md#1-検証項目)を再現する。受け取り側は Sandbox 内で動く `ShelfSpike`、送り側は Sandbox 外の `DragSource`。どちらも Okineko 本体とは別のアプリである。

## ファイルを用意する

リポジトリのルートから実行する。`build.sh` はこの実験の `build/` を作り直す。

```sh
cd spikes/phase0
./build.sh
work=$(mktemp -d "$PWD/build/trial.XXXXXXXX")
mkdir "$work/src" "$work/dest"
echo alpha > "$work/src/a.txt"
echo beta > "$work/src/b.txt"
echo control > "$work/control.txt"
open "$work/dest"
open -n --env SPIKE_CONTROL_PATH="$work/control.txt" build/ShelfSpike.app
open -n build/DragSource.app --args "$work/src/a.txt" "$work/src/b.txt"
```

`control.txt` はアプリにパスだけを知らせる対照用のファイル。ドロップしない。

## ドラッグして保存先を確かめる

1. DragSource からパネルまで、途中でポインタを振りながらドラッグする。
2. 60 秒後の読み取りも調べる場合は、ドロップ後に 60 秒以上待つ。
3. パネルから Finder の `dest` にドラッグする。両方のコピーが完了してから同じターミナルで照合する。

```sh
cmp "$work/src/a.txt" "$work/dest/a.txt" && cmp "$work/src/b.txt" "$work/dest/b.txt"
/usr/bin/log show --last 5m --style compact --predicate 'subsystem == "dev.keimvm.ShelfSpike"'
```

`cmp` が両方とも無出力で成功すれば、保存先と元のファイルの内容が一致する。ログの `U1` はイベント受信、`U2` はペーストボードの変化、`U3` はアクセスと転送、`U4` はパネルと前面アプリを示す。[当時の観測結果](../../docs/verification.md#2-phase-0-検証結果2026-10-21)と比較する。

## 座標を指定して再現する場合

`build/driver` は実際の画面にマウスイベントを送る。実行元にはアクセシビリティ権限が必要。以下は 1800 × 1169 pt の画面での例で、左上が原点。送信前に DragSource、パネル、Finder の空の保存先の位置に合わせる。

```sh
build/driver drag 280 789 1010 789 shake
build/driver drag 1010 789 650 700
```

DragSource は Cocoa 座標 (200, 300) に 160 × 160 pt で開く。`ShelfSpike` 起動時に `SPIKE_LEVEL` を `floating`、`statusBar`、`popUpMenu` から選べる。背景のドラッグでパネルも動く条件は `SPIKE_MOVABLE_BG=1` で再現する。
