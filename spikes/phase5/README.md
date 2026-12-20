# シェイクの感度を比較する

[製品の判定処理](../../Shelf/Drag/ShakeDetector.swift)に合成軌跡を与える試験と、画面上でドラッグする試験を分けて実行できる。判断の根拠は[検証記録 §3](../../docs/verification.md#3-phase-5-検証結果2026-10-22)にある。

## 画面を操作せずに感度を比較する

リポジトリのルートから実行する。`Harness/Candidates.swift` は製品の感度設定をコマンドライン引数に置き換える。製品の値で比較する場合は `--set` を省略しない。

```sh
cd spikes/phase5
mkdir -p build
swiftc -swift-version 5 -O ../../Shelf/Drag/ShakeDetector.swift Harness/Candidates.swift Harness/main.swift -o build/harness
./build/harness --set standard=4,24,0.9 high=3,24,0.8 highest=3,20,1.1
HZ=60 ./build/harness --set standard=4,24,0.9
```

値は反転回数、最小距離（pt）、時間窓（秒）の順。任意の 4 番目の値で反転角を指定できる。`HZ` はイベントの頻度。意図したシェイクの検出率と通常のドラッグでの誤検出を両方見る。実際の手で振ったときの操作感は別途確認する。

## 画面上でドラッグする

実行元にアクセシビリティ権限が必要。ドライバは画面上の座標を操作する。検証用の環境で Okineko を 1 つだけ起動し、シェイクをオンにする。上と同じ `spikes/phase5` で実行する。

`../phase0/build.sh` は Phase 0 の `build/` を作り直す。残したい試料があれば先に退避する。

```sh
swiftc -swift-version 5 -O Driver/main.swift -o build/driver
../phase0/build.sh
echo alpha > build/sample.txt
open -n ../phase0/build/DragSource.app --args "$PWD/build/sample.txt"
```

座標は画面左上が原点。DragSource の中央は画面の高さが 1169 pt なら (280, 789) になる。位置を確認し、以下の座標を画面に合わせる。

```sh
./build/driver shake 280 789 --amp 80 --swings 6 --ms 150
./build/driver shakedrop 280 789 900 600
```

`shake` は振って元に戻し、表示されたウインドウを報告する。既定では前後にシェルフを隠すボタンをクリックする。`--keep` で省略できる。`shakedrop` は新しく現れたパネルを探すので、開始時にシェルフを隠しておく。`no-shelf` が出たら、新しいパネルを検出できていない。
