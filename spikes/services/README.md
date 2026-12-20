# Finder の選択をサービスで受け取る

[検証記録 §4](../../docs/verification.md#4-services-による新規シェルフに置くの検証2026-10-24)で調べた旧 F13 の実験。`ServiceSpike` が、ファイルを受け取る `placeFiles` と、何も受け取らない `openEmpty` を登録する。現在の Okineko はどちらも使わない。

## 試料とサービスを用意する

リポジトリのルートで実行する。`build.sh` はこの実験の `build/` を作り直す。既定のショートカットに使う `$^~@N` は ⇧⌃⌥⌘N を表す。

```sh
cd spikes/services
KEY_FILES='$^~@N' ./build.sh
work=$(mktemp -d "$PWD/build/trial.XXXXXXXX")
mkdir "$work/src"
echo alpha > "$work/src/a.txt"
echo beta > "$work/src/b.txt"
echo control > "$work/control.txt"
open -n --env SPIKE_CONTROL_PATH="$work/control.txt" build/ServiceSpike.app
open "$work/src"
```

## 選択と入力先を確認する

1. Finder で試料 2 件だけを選び、⇧⌃⌥⌘N を押す。
2. ログの `placeFiles` で件数と型を確認する。渡した 2 件の `readable` と `bookmark` を、渡していない `control.txt` の読み取り結果と比べる。
3. 呼び出し時、0.2 秒後、1 秒後の `frontmost` で、どのアプリが前面にいるか確認する。

```sh
/usr/bin/log show --last 5m --info --style compact --predicate 'subsystem == "dev.keimvm.ServiceSpike"'
```

合成入力を使う場合、実行元にはアクセシビリティ権限が必要。`build/driver key 0 cmd` で ⌘A、`build/driver key 45 ctrl opt cmd shift` で ⇧⌃⌥⌘N を送る。入力は前面アプリに届くので、送信時に対象の Finder ウインドウが前面にあることを確かめる。

別条件を試すには、ビルド時に `KEY_EMPTY` で `openEmpty` のキーを指定する。アプリ起動時には `SPIKE_RESTORE` に `deactivate` または `previous` を指定して入力先の戻し方を切り替えられる。`SPIKE_HOTKEY=1` は ⌃⌥⌘N を `RegisterEventHotKey` にも登録する。

## 検証後に登録を外す

登録を残すと他のショートカットと重なるため、同じターミナルで次を実行する。

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u build/ServiceSpike.app
/System/Library/CoreServices/pbs -update
```
