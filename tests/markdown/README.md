# 開発版で Markdown の読み取りを調べる

リポジトリのルートで次を実行する。検証用のパネルを表示するので、終了まで前面アプリを切り替えない。

```sh
tests/markdown/run.sh
```

[検証用パネル](Panel.swift)が 100 件から 3 件を ⌘クリックで選び、順序を変えて Markdown の本文を照合する。クリックのたびにキー入力がシェルフへ移っていないことを確かめる。原本の改名後に旧パスへ別ファイルを置く場合も含む。以下の両方が出ると成功する。途中で終わった場合は失敗する。

- `PASS selection and reorder reads=0, preview reads=3 in selection order`。選択と順序変更では読まず、確認時だけ選択順に本文を読んだ。
- `PASS originals unchanged, non-key panel, same frontmost app`。原本と旧パスの別ファイルが残り、前面アプリも変わらなかった。

[本文の照合 §16](../../docs/verification.md#16-指定した資料で-markdown-を組み立てる152026-12-19)と[複数選択 §18](../../docs/verification.md#18-複数選択と-markdown-のコピー162026-12-19)を参照。クリップボードへの書き込みまで調べる場合は[通し試験](../integration/README.md)を使う。
