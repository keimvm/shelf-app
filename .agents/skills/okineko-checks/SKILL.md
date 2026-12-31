---
name: okineko-checks
description: Okineko の Swift ソースやテストを探し、対象スイートと実行先を選ぶ。Xcode の選択、macvm でのアプリ間ドラッグやキー入力、ログと終了コードの確認にも使う。
---

# Okineko の検証手順

作業ツリーのルートで実行する。目的ごとのテストは[開発ガイド](../../../docs/development.md#変更した部分に絞る)で探せる。

## ソースと対象を絞る

型名とファイル名が異なることがある。宣言を検索し、拡張子のパターンは引用して検索ツールに渡す。zsh は一致しないワイルドカードが 1 つあるだけでコマンド全体を実行しない。

```sh
rg -n -g '*.swift' '\b(class|struct|enum|actor|protocol) (ShelfNoticeRow|FileResult)\b' Shelf ShelfTests
rg --files Shelf -g '*.entitlements'
rg --files ShelfTests | rg 'Preview|QuickLook'
scripts/test.sh --plan --repeat 2 FileReferenceTests OpeningOriginalsTests
```

`--plan` はスイート名を照合し、画面が必要なものが混ざる場合はまとめて VM で実行するコマンドを表示する。候補はソースで確認してから使う。メソッド指定は実行時に Xcode の一覧と照合する。File Promise の受信と削除の順序だけなら [promise-lifetime](../promise-lifetime/SKILL.md) を使う。

## ビルドと記録の調査

`scripts/build.sh` と `scripts/test.sh` は Xcode を選択する。単独で Xcode のツールを使うときも同じ選択を引き継ぐには、コマンドの前に `scripts/with-xcode.sh` を付ける。指定済みの `DEVELOPER_DIR` が優先される。

```sh
scripts/with-xcode.sh xcodebuild -version
scripts/with-xcode.sh xcrun --find xcresulttool
```

## 共有 VM で記録を残す

[vm-check.sh](../../../scripts/vm-check.sh) は macvm の標準出力・標準エラーを毎回別のログに保存し、末尾と終了コードを返す。zsh の `status` は読み取り専用で、`path` への代入はコマンドの検索先を変える。ログ名は冒頭、成果物の場所はログの `macvm: 成果物` で確認する。VM には順番が来た時点のソースが転送される。

| 目的 | コマンド |
|---|---|
| Swift 全件 | `scripts/vm-check.sh test` |
| [猫の仕分け](../../../tests/shelf-window/README.md#猫の仕分けだけを確かめる) | `scripts/vm-check.sh cats` |
| [猫の間の移動・追加と PDF の追加](../../../tests/shelf-window/README.md#猫の間のドラッグだけを確かめる) | `scripts/vm-check.sh transfer` |
| [通常のドラッグと開閉](../../../tests/shelf-window/README.md) | `scripts/vm-check.sh drag` |
| [実キー入力](../../../tests/keyboard/README.md)のビルド・事前確認・実操作 | `scripts/vm-check.sh keyboard` |

猫の仕分けでは解放前の輪郭と、受け取った猫・内容を別々に確認する。入力先は前面アプリに加え、クリックやアプリ指定を挟まずに次のキーが届いた先で判定する。キー入力の終了コード 4 は一部未確認。`result.json` の `untried` が件数、`trials` 内の `unverified` が理由を示す。
