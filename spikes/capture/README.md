# 1 つのサービスでファイル、テキスト、URL を受け取る

廃止した F13 の[検証記録 §6](../../docs/verification.md#6-1-つのサービスでファイルテキストurl-を受け取る2026-10-24)を再現する。検証アプリ `CaptureSpike` は `NSSendFileTypes` と `NSSendTypes` の両方を宣言する。現在の Okineko はこのサービスを登録しない。

## 3 種類の入力を送る

リポジトリのルートから実行する。検証用のサービスが macOS に登録される。`build.sh` はこの実験の `build/` を作り直す。

```sh
cd spikes/capture
KEY='^~@p' ./build.sh
work=$(mktemp -d "$PWD/build/trial.XXXXXXXX")
echo alpha > "$work/a.txt"
echo control > "$work/control.txt"
open -n --env SPIKE_CONTROL_PATH="$work/control.txt" build/CaptureSpike.app
```

起動後に同じターミナルで実行する。ドライバは `NSApplication.shared` を初期化してから `NSPerformService` を呼ぶ。キー入力は合成しない。

```sh
build/driver "CaptureSpike: Put" file "$work/a.txt"
build/driver "CaptureSpike: Put" text "hello shelf"
build/driver "CaptureSpike: Put" url https://example.com/page
/usr/bin/log show --last 5m --info --style compact --predicate 'subsystem == "dev.keimvm.CaptureSpike"'
```

`performed=true` でも受信側が空だった例がある。各 `put` 行の `files`、`textLength`、`urls` で内容を確認する。`a.txt` は受信後に読めるか、`control.txt` は渡さずに読めていないかを比べる。

## 検証後にサービス登録を外す

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u build/CaptureSpike.app
/System/Library/CoreServices/pbs -update
```
