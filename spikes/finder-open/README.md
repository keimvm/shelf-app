# Finder から開いたファイルのアクセス権を調べる

[検証記録 §5](../../docs/verification.md#5-apple-events-による-finder-の選択項目の取得2026-10-24)の旧 F13 の実験。検証用の `OpenSpike` で `application(_:open:)` に届く URL と、パスだけを知っているファイルの読み取り可否を比べる。

## 通常の Sandbox で試す

リポジトリのルートから実行する。`build.sh` はこの実験の `build/` を作り直す。書類タイプの宣言が macOS に登録される。

```sh
cd spikes/finder-open
./build.sh
work=$(mktemp -d "$PWD/build/trial.XXXXXXXX")
echo alpha > "$work/a.txt"
echo control > "$work/control.txt"
open -n --env SPIKE_CONTROL_PATH="$work/control.txt" build/OpenSpike.app
open -R "$work/a.txt"
```

Finder で選択されているのが検証用の `a.txt` だけであることを確かめる。次の AppleScript は Finder に現在の選択を開くよう求める。実行元に対してオートメーションの許可画面が出る場合がある。

```sh
APP="$PWD/build/OpenSpike.app" osascript -e 'tell application "Finder" to open (get selection) using (POSIX file (system attribute "APP") as alias)'
```

当時は Finder 経由でエラーになった。同じファイルを `open -a` から渡し、`open count`、`readable`、`bookmark` と対照用の `control` を比べる。

```sh
open -a "$PWD/build/OpenSpike.app" "$work/a.txt"
/usr/bin/log show --last 5m --info --style compact --predicate 'subsystem == "dev.keimvm.OpenSpike"'
```

## 当時の条件を再現する場合

ビルド時の `RANK` と `ROLE` は書類タイプの `LSHandlerRank` と `CFBundleTypeRole` に対応する。既定は `None` と `Viewer`。

`ENTITLEMENTS=OpenSpike/ReadOnly.entitlements ./build.sh` は `/` に対する読み取り例外を追加する。製品の [N2](../../docs/PRD.md#6-非機能要件) の範囲を超えるため、この旧方式の比較にだけ使う。`SPIKE_CONTROL_PATH` にデスクトップなどの保護された場所を指定すると、アクセス許可を求められる場合がある。

## 検証後に書類タイプの登録を外す

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u build/OpenSpike.app
```
