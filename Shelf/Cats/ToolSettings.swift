import Foundation

enum ShelfTool: String, CaseIterable, Sendable {
    case text, html, markdown, zip, copyLink, copyName

    var title: String {
        switch self {
        case .text: "本文を確認"
        case .html: "HTML ファイルにする"
        case .markdown: "Markdown にまとめる"
        case .zip: "ZIP にまとめる"
        case .copyLink: "リンクをコピー"
        case .copyName: "ファイル名をコピー"
        }
    }
}

enum ToolInput: String, CaseIterable, Sendable {
    case png, jpeg, heic, text, web, txt, html, other, multiple

    var fileExtensions: [String] {
        switch self {
        case .png: ["png"]
        case .jpeg: ["jpg", "jpeg"]
        case .heic: ["heic"]
        case .txt: ["txt"]
        case .html: ["htm", "html"]
        case .text, .web, .other, .multiple: []
        }
    }

    var tools: [ShelfTool] {
        switch self {
        case .text: [.text, .html]
        case .web: [.copyLink]
        case .multiple: [.markdown, .zip]
        case .png, .jpeg, .heic, .txt, .html, .other: [.copyName]
        }
    }

    fileprivate var defaultVisible: Set<ShelfTool> {
        Set(tools).subtracting([.copyName, .copyLink])
    }
}

struct ToolSettings: Equatable, Sendable {
    var htmlFilename: HTMLFilename = .index
    var includesExtension = true
    private var orders: [ToolInput: [ShelfTool]] = [:]
    private var enabled: [ToolInput: Set<ShelfTool>] = [:]

    func order(for input: ToolInput) -> [ShelfTool] {
        orders[input] ?? input.tools
    }

    func visible(for input: ToolInput) -> [ShelfTool] {
        let visible = enabled[input] ?? input.defaultVisible
        return order(for: input).filter(visible.contains)
    }

    mutating func setVisible(_ visible: Bool, tool: ShelfTool, for input: ToolInput) {
        guard input.tools.contains(tool) else { return }
        var tools = enabled[input] ?? input.defaultVisible
        if visible { tools.insert(tool) } else { tools.remove(tool) }
        enabled[input] = tools == input.defaultVisible ? nil : tools
    }

    mutating func move(_ tool: ShelfTool, to index: Int, for input: ToolInput) {
        var tools = order(for: input)
        guard let old = tools.firstIndex(of: tool), tools.indices.contains(index) else { return }
        tools.remove(at: old)
        tools.insert(tool, at: index)
        orders[input] = tools == input.tools ? nil : tools
    }

    mutating func reset(_ input: ToolInput) {
        orders[input] = nil
        enabled[input] = nil
    }
}

extension ShelfItem {
    var toolInput: ToolInput? {
        guard isAvailable else { return nil }
        switch self {
        case .generated(_, .text): return .text
        case .generated(_, .webURL): return .web
        case .generated(_, .promise): return nil
        case .file(let reference):
            guard reference.identity?.isDirectory == false else { return nil }
            let ext = url.pathExtension.lowercased()
            return ToolInput.allCases.first { $0.fileExtensions.contains(ext) } ?? .other
        }
    }
}
