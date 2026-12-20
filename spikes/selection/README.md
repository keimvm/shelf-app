# 項目の選択順とドラッグ対象を確かめる

## 開発版で Markdown の読み取りを調べる

リポジトリのルートで次を実行する。検証用のパネルを表示するので、終了まで前面アプリを切り替えない。

```sh
spikes/selection/markdown/run.sh
```

[検証用パネル](markdown/Panel.swift)が 100 件から 3 件を選び、順序を変えて Markdown の本文を照合する。原本の改名後に旧パスへ別ファイルを置く場合も含む。以下の両方を確認する。

- `PASS selection and reorder reads=0, preview reads=3 in selection order`。選択と順序変更では読まず、確認時だけ選択順に本文を読んだ。
- `PASS originals unchanged, non-key panel, same frontmost app`。原本と旧パスの別ファイルが残り、前面アプリも変わらなかった。

[本文の照合 §16](../../docs/verification.md#16-指定した資料で-markdown-を組み立てる152026-12-19)と[複数選択 §18](../../docs/verification.md#18-複数選択と-markdown-のコピー162026-12-19)を参照。クリップボードへの書き込みまで調べる場合は[通し試験](../integration/README.md)を使う。

## 選択を導入する前の実装と試作を比較する

比較の基準は選択を導入する前の `6490eb0`。このコミットがある Git 作業ツリーで実行する。ビルド時に当時のソースを `build/6490eb0/` に展開し、ビューに [Selection.patch](Selection.patch) を当てる。製品は起動しない。
検証用アプリの Bundle ID は `dev.keimvm.SelectionSpike.<作業場所のチェックサム>`。製品と同じ Entitlements で ad-hoc 署名し、実行ごとに専用コンテナ内の別フォルダを使う。

### イベントを再生する

リポジトリのルートから実行する。パネルは画面に出さない。システムにマウスやキーのイベントを送らない。

```sh
cd spikes/selection
./build.sh
app=build/Selection.app/Contents/MacOS/Selection
NSUnbufferedIO=YES "$app" test
```

[Replay.swift](Replay.swift) のイベントをビューに渡す。`PASS current`、`PASS order`、`PASS reorder` の 3 行を確認する。`current` でセルの再利用時に別項目を渡した場合は、当時の挙動として `stale press` を記録する。試作で同じことが起きると失敗する。

### 取り出しの準備時間を測る

ビルド後、同じディレクトリで実行する。

```sh
./benchmark.sh
./benchmark.sh profile
```

- `benchmark.sh` は別プロセスで試料を 100 件作り、専用の名前付きペーストボードに URL を書く。[Benchmark.swift](Benchmark.swift) が導入前と試作の準備時間を交互に測る。1 回ごとの値、中央値、範囲、差をミリ秒で出す。照合失敗、または中央値が 20% 超かつ 1 ms 超遅くなった場合は異常終了する。
- `profile` は別実行で 250 回ずつ繰り返す。処理中のスタックを `build/profile.txt` に記録する。計測値には含めない。

## 画面で試す

上のビルド後に同じシェルで 1 案ずつ起動する。比較するアプリに文字を入力できる状態にしておく。Finder の宛先には試験用の空フォルダを使う。

```sh
"$app" panel current
"$app" panel order
"$app" panel reorder
```

`current` は選択導入前の操作、`order` はクリック順の番号、`reorder` は番号と下部の **↑** を試す。最初の 5 件は引用文、URL、HTML コード、UTF-8 不正のテキスト、不在のファイル。初期表示は右上 4 件、受信待ち 1 件、失敗 1 件。下部の処理対象には冒頭の 3 試料だけを使う。外から置いたファイルの本文は読まない。

1. 別アプリを前面にし、引用文を押して待つ。離した後にそのまま文字を打ち、元のアプリに入るか確認する。各操作の前後でも入力先を確認する。
2. 未選択の URL を Finder へドラッグする。次にコードをドラッグし、Esc で中止する。Finder から試験用ファイルを項目の上に持ってきてドロップする。外部ドラッグ中に取り出しが始まらないか見る。
3. 右上の件数からドラッグして中止する。項目と背景の右クリック、背景のクリック、上端のハンドル移動、項目左上の **×** を試す。
4. 試作を再起動する。コードをクリックし、URL、引用文の順に ⌘クリックする。下部の順を「コード、引用文、URL」に直す。`order` は URL を ⌘クリックで外して追加し直す。`reorder` は引用文の **↑** を押す。
5. 残り 2 件を ⌘クリックで加え、下部の選択順・処理対象件数・除外理由と右上の数を比べる。**後着を受信**、**全解除** の順に押す。棚の並びが変わらず、下部が閉じることを確かめる。

各行の `front` は前面アプリの Bundle ID、`key` はパネルがキーかどうか。`panel` 行の `CG items` と `all` は左上原点の画面座標。`selected`、`targets`、`drag` はその時点の棚の先頭を 1 とした選択順、処理対象、ドラッグ対象。`count` は右上の件数、`tools` は下部の表示状態。`ended operation=1` はコピー、`0` は中止。クリックの結果は `click` または `after leftMouseUp` を見る。

コピーの完了後、起動元の端末で Ctrl+C を押して終了する。手動用は起動時に表示した `storage` に試料が残る。検証記録と判断は [検証記録 §12](../../docs/verification.md#12-項目の選択と直接ドラッグ82026-12-19) にある。
