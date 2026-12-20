import AppKit

let run = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
guard run.lastPathComponent.hasPrefix("run."), CommandLine.arguments.count == 2 else {
    print("検証用フォルダで ./board A|url|check|B|release を実行してください")
    exit(2)
}
let id = "dev.keimvm.ShelfIntegration." + run.pathExtension
let board = NSPasteboard(name: .init(id))
switch CommandLine.arguments[1] {
case "A", "B":
    let text = try String(contentsOfFile: CommandLine.arguments[1] + ".txt", encoding: .utf8)
    board.clearContents()
    guard board.setString(text, forType: .string) else { exit(1) }
case "url":
    board.clearContents()
    guard board.setString("https://example.org/shelf", forType: .URL) else { exit(1) }
case "check":
    let expected = """
    引用

    ```text
    資料の引用
    二行目
    ```

    出典：<https://example.org/shelf>

    ファイル名：` Page.html `

    ```html
    <p>原本</p>
    ```
    """
    guard board.data(forType: .string) == Data(expected.utf8) else {
        print("Markdown の内容または順序が違います")
        exit(1)
    }
    print("Markdown の全文が一致しました")
case "release":
    board.releaseGlobally()
default:
    exit(2)
}
