import Foundation

struct MarkdownPreview {
    enum Reason: Error {
        case removed, missing, unsupported, tooLarge, invalidText, invalidLink, unreadable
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

    func matchesSelection(_ selectedIDs: [ShelfItem.ID], in shelf: Shelf) -> Bool {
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
        refreshFiles()
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var remaining = 4 * 1024 * 1024
        return MarkdownPreview(entries: ids.map { id in
            let result = byID[id]?.markdown(remaining: &remaining) ?? .failure(.removed)
            return MarkdownPreview.Entry(id: id, result: result)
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
}

private extension ShelfItem {
    func markdown(remaining: inout Int) -> Result<String, MarkdownPreview.Reason> {
        func read(_ identity: FileIdentity?) throws -> Data {
            guard let identity, !identity.isDirectory else { throw MarkdownPreview.Reason.unsupported }
            return try identity.withVerifiedFile(at: url) { handle, size in
                guard size <= min(1024 * 1024, remaining) else { throw MarkdownPreview.Reason.tooLarge }
                remaining -= size
                let data = try handle.read(upToCount: size) ?? Data()
                guard data.count == size, try handle.seekToEnd() == size else {
                    throw MarkdownPreview.Reason.unreadable
                }
                return data
            }
        }

        if case .file(let reference) = self, reference.availability == .unreadable { return .failure(.unreadable) }
        guard isAvailable else { return .failure(.missing) }
        do {
            switch self {
            case .generated(_, .promise):
                return .failure(.unsupported)
            case .generated(let file, .text):
                let block = try Self.codeBlock(read(file.identity), language: "text")
                return .success("引用\n\n\(block)")
            case .generated(let file, .webURL):
                let data = try read(file.identity)
                guard let link = Self.webLink(data) else { return .failure(.invalidLink) }
                return .success("出典：<\(link)>")
            case .file(let reference):
                guard supportsMarkdown else { return .failure(.unsupported) }
                let block = try Self.codeBlock(read(reference.identity), language: "html")
                let line = name.components(separatedBy: .newlines).joined(separator: " ")
                let ticks = Self.delimiter(for: line, minimum: 1)
                return .success("ファイル名：\(ticks) \(line) \(ticks)\n\n\(block)")
            }
        } catch let reason as MarkdownPreview.Reason {
            return .failure(reason)
        } catch CocoaError.fileReadNoSuchFile, POSIXError.ENOENT, POSIXError.ELOOP {
            return .failure(.missing)
        } catch {
            return .failure(.unreadable)
        }
    }

    static func webLink(_ data: Data) -> String? {
        struct Location: Decodable { let URL: String }

        guard let link = try? PropertyListDecoder().decode(Location.self, from: data).URL,
              let parts = URLComponents(string: link, encodingInvalidCharacters: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        if parts.rangeOfPort != nil {
            guard let port = parts.port, UInt16(exactly: port) != nil else { return nil }
        }
        if host.hasPrefix("["), host.hasSuffix("]") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1 else { return nil }
        } else {
            // A percent escape can hide a separator or control character inside the host.
            let invalid = CharacterSet(charactersIn: "%#/:<>?@[\\]^|").union(.controlCharacters).union(.whitespacesAndNewlines)
            guard host.rangeOfCharacter(from: invalid) == nil else { return nil }
        }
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
