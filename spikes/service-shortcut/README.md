# サービスのショートカット設定を検証する

旧 F13 を廃止した判断の根拠は[検証記録 §7](../../docs/verification.md#7-サービスのショートカットをアプリから変える2026-10-24)にある。検証アプリ `PrefsSpike` は製品と同じ 3 権限を使い、サービス設定を管理する `pbs` ドメインの同期を試す。

## 読み書きの結果を比べる

`PrefsSpike` は検証用のキー `PrefsSpikeProbe` に値を書いて削除する。利用者のショートカットを含む `NSServicesStatus` は読み取りだけに使う。リポジトリのルートで実行する。`build.sh` はこの実験の `build/` を作り直す。

```sh
cd spikes/service-shortcut
./build.sh
open -W -n build/PrefsSpike.app
/usr/bin/log show --last 1m --info --style compact --predicate 'subsystem == "dev.keimvm.PrefsSpike"'
defaults read pbs PrefsSpikeProbe
```

`write probe` の `synchronize` と `readBack` を分けて確認する。同じプロセスで値を読み返せても、検証時には同期が失敗した。最後の `defaults read` は削除後に値が残っていないことを調べる。「見つからない」場合は終了コードが 0 以外になる。これだけでは同期の成否は判定できない。

`handler` 行はキーボード設定の URL を扱うアプリを示す。設定画面のどこまで開くかはこの実験では確認しない。

## 登録を外す

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u build/PrefsSpike.app
```
