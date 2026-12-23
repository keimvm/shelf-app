import Foundation

struct MarkdownPreview {
    enum Reason: Error, Equatable {
        case removed, unsupported, tooLarge, invalidText, invalidLink, problem(ItemProblem)
    }

    struct Entry {
        let id: ShelfItem.ID
        let result: Result<String, Reason>
    }

    struct Omission: Equatable {
        let id: ShelfItem.ID
        let reason: Reason
    }

    let entries: [Entry]
    var ids: [ShelfItem.ID] { entries.map(\.id) }

    var body: String {
        entries.compactMap { try? $0.result.get() }.joined(separator: "\n\n")
    }

    var omissions: [Omission] {
        entries.compactMap { entry in
            guard case .failure(let reason) = entry.result else { return nil }
            return Omission(id: entry.id, reason: reason)
        }
    }

    @MainActor func matchesSelection(_ selectedIDs: [ShelfItem.ID], in shelf: Shelf) -> Bool {
        ids == selectedIDs && Set(selectedIDs).isSubset(of: shelf.items.lazy.map(\.id))
    }

    func hasSameResults(as other: MarkdownPreview) -> Bool {
        entries.elementsEqual(other.entries) { left, right in
            guard left.id == right.id else { return false }
            switch (left.result, right.result) {
            case (.success(let a), .success(let b)): return a.utf8.elementsEqual(b.utf8)
            case (.failure(let a), .failure(let b)): return a == b
            default: return false
            }
        }
    }
}

extension Shelf {
    func markdown(for ids: [ShelfItem.ID]) -> MarkdownPreview {
        let byID = refreshedItems(ids).byID
        let deadline = DispatchTime.now() + Self.patience
        var remaining = 4 * 1024 * 1024
        return MarkdownPreview(entries: ids.map { id in
            guard let item = byID[id] else { return MarkdownPreview.Entry(id: id, result: .failure(.removed)) }
            let read = reading(item, by: deadline) { [remaining] in
                var remaining = remaining
                let result = item.markdown(remaining: &remaining)
                return (result: result, remaining: remaining)
            }
            remaining = read?.remaining ?? remaining
            return MarkdownPreview.Entry(id: id, result: read?.result ?? .failure(.problem(.unanswered)))
        })
    }
}

extension ShelfItem {
    var supportsMarkdown: Bool {
        switch self {
        case .generated(_, .text), .generated(_, .webURL): true
        case .generated(_, .promise): false
        case .file(let reference):
            reference.identity?.isDirectory == false && ["html", "htm"].contains(url.pathExtension.lowercased())
        }
    }

    func webLinkForCopy() -> String? {
        var remaining = Self.sourceLimit
        guard case .generated(let file, .webURL) = self, file.isAvailable,
              let data = try? read(file.identity, remaining: &remaining) else { return nil }
        return Self.webLink(data)
    }
}

private extension ShelfItem {
    static let sourceLimit = 1024 * 1024

    func read(_ identity: FileIdentity?, remaining: inout Int) throws -> Data {
        guard let identity, !identity.isDirectory else { throw MarkdownPreview.Reason.unsupported }
        return try identity.withVerifiedFile(at: url) { handle, size in
            guard size <= min(Self.sourceLimit, remaining) else { throw MarkdownPreview.Reason.tooLarge }
            remaining -= size
            let data = try handle.read(upToCount: size) ?? Data()
            guard data.count == size, try handle.seekToEnd() == size else {
                throw MarkdownPreview.Reason.problem(.unreadable)
            }
            return data
        }
    }

    func markdown(remaining: inout Int) -> Result<String, MarkdownPreview.Reason> {
        if let problem { return .failure(.problem(problem)) }
        do {
            switch self {
            case .generated(_, .promise):
                return .failure(.unsupported)
            case .generated(let file, .text):
                let block = try Self.codeBlock(read(file.identity, remaining: &remaining), language: "text")
                return .success("引用\n\n\(block)")
            case .generated(let file, .webURL):
                let data = try read(file.identity, remaining: &remaining)
                guard let link = Self.webLink(data) else { return .failure(.invalidLink) }
                return .success("出典：<\(link)>")
            case .file(let reference):
                guard supportsMarkdown else { return .failure(.unsupported) }
                let block = try Self.codeBlock(read(reference.identity, remaining: &remaining), language: "html")
                let line = name.singleLineFilename
                let ticks = Self.delimiter(for: line, minimum: 1)
                return .success("ファイル名：\(ticks) \(line) \(ticks)\n\n\(block)")
            }
        } catch let reason as MarkdownPreview.Reason {
            return .failure(reason)
        } catch CocoaError.fileReadNoSuchFile, POSIXError.ENOENT, POSIXError.ELOOP {
            return .failure(.problem(.missing))
        } catch {
            return .failure(.problem(.unreadable))
        }
    }

    static func webLink(_ data: Data) -> String? {
        struct Location: Decodable { let URL: String }

        guard let link = try? PropertyListDecoder().decode(Location.self, from: data).URL,
              Self.webURL(link) != nil else { return nil }
        return link
    }

    static func codeBlock(_ data: Data, language: String) throws -> String {
        let binary = CharacterSet(charactersIn: "\u{0}"..."\u{1F}").subtracting(CharacterSet(charactersIn: "\t\n\r"))
        guard let text = data.strictUTF8, text.rangeOfCharacter(from: binary) == nil else {
            throw MarkdownPreview.Reason.invalidText
        }
        let ticks = delimiter(for: text, minimum: 3)
        let separator = switch text.last {
        case nil, "\n", "\r", "\r\n": ""
        default: "\n"
        }
        return "\(ticks)\(language)\n\(text)\(separator)\(ticks)"
    }

    static func delimiter(for text: String, minimum: Int) -> String {
        var length = minimum
        var run = 0
        for byte in text.utf8 {
            if byte == 0x60 {
                run += 1
                length = max(length, run + 1)
            } else {
                run = 0
            }
        }
        return String(repeating: "`", count: length)
    }
}
