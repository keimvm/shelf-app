import Foundation
import os

/// How much the forms read. What they make stays in memory until it is handed out (N5).
struct FormBudget: Sendable {
    /// One piece of text.
    static let textLimit = 1024 * 1024
    /// All text together.
    var text = 4 * 1024 * 1024
    /// Pictures, PDFs and web documents together, as much as the files of a ZIP.
    var files = ZIPArchive.sizeLimit
    var singleNote = false
    /// On disks without reliable change times the copy button compares the bytes instead.
    var recheck: [ShelfItem.ID: Data]?
}

/// What was read of one selected item.
enum FormSource: Sendable {
    case text(String)
    case link(String)
    case image(Data)
    case pdf(Data)
}

/// An item that a form left out.
struct OmittedItem: Equatable, Sendable {
    let id: ShelfItem.ID
    let name: String
    let reason: FormOmission
}

/// A form that made nothing: why, and of which item if it is about one.
struct FormFailure: Error, Equatable {
    let reason: String
    var item: String?
    var omitted: [OmittedItem] = []

    /// Nothing was left of `items` to make `form` of.
    init(_ form: ShelfForm, nothingOf omitted: [OmittedItem]) {
        if omitted.count == 1 {
            self.init(reason: omitted[0].reason.explanation, item: omitted[0].name)
        } else {
            let what = form == .pdf ? "PDF にできませんでした" : "文字を取り出せませんでした"
            self.init(reason: "選んだ\(omitted.count)件は、どれも\(what)")
            self.omitted = omitted
        }
    }

    init(reason: String, item: String? = nil) {
        self.reason = reason
        self.item = item
    }
}

extension FormOmission {
    /// A whole sentence, for when nothing else is left to show.
    var explanation: String {
        switch self {
        case .unsupported: "この種類は対象外です"
        case .tooLarge: "サイズの上限を超えています。小さいファイルで試してください"
        case .invalidText: "UTF-8 のテキストとして読めません"
        case .invalidLink: "Web リンクとして読めません"
        case .noText: "文字が見つかりませんでした"
        case .locked: "パスワードやコピーの制限で保護された PDF は使えません"
        case .damaged: "ファイルを開けませんでした"
        case .problem(let problem): "\(problem.title)：\(problem.advice)"
        }
    }
}

extension ShelfItem {
    /// Reads what a page or text can be made of. The file is checked to be the one that was put on the shelf, and
    /// nothing is followed from it: no link is opened and no folder is looked into.
    ///
    /// It can wait for a disk or a server, so it runs off the main thread.
    func source(within budget: inout FormBudget) -> Result<FormSource, FormOmission> {
        if let problem { return .failure(.problem(problem)) }
        if original != nil {
            let answer = FormRead.read(self, budget: budget)
            budget = answer.budget
            return answer.source
        }
        return readSource(within: &budget)
    }

    fileprivate func readSource(within budget: inout FormBudget,
                                cancelled: () -> Bool = { Task.isCancelled }) -> Result<FormSource, FormOmission> {
        do {
            switch material {
            case .other:
                return .failure(.unsupported)
            case .text, .html:
                let limit = budget.singleNote ? Int.max : min(FormBudget.textLimit, budget.text)
                let data = try read(limit: limit, from: &budget.text, cancelled: cancelled)
                if version == nil { budget.recheck?[id] = data }
                guard let text = Self.plainText(data) else { return .failure(.invalidText) }
                return .success(.text(text))
            case .link:
                let data = try read(limit: min(FormBudget.textLimit, budget.text), from: &budget.text, cancelled: cancelled)
                guard let link = Self.webLink(data) else { return .failure(.invalidLink) }
                return .success(.link(link))
            case .image:
                let data = try read(limit: budget.files, from: &budget.files, cancelled: cancelled)
                if version == nil { budget.recheck?[id] = data }
                return .success(.image(data))
            case .pdf:
                let data = try read(limit: budget.files, from: &budget.files, cancelled: cancelled)
                if version == nil { budget.recheck?[id] = data }
                return .success(.pdf(data))
            }
        } catch let reason as FormOmission {
            return .failure(reason)
        } catch CocoaError.fileReadNoSuchFile, POSIXError.ENOENT, POSIXError.ELOOP {
            return .failure(.problem(.missing))
        } catch {
            return .failure(.problem(.unreadable))
        }
    }

    /// A file that is too large is not read, and leaves what remains to the items after it.
    func read(limit: Int, from remaining: inout Int, cancelled: () -> Bool = { Task.isCancelled }) throws -> Data {
        guard let identity, !identity.isDirectory else { throw FormOmission.unsupported }
        return try identity.withVerifiedFile(at: url) { handle, size in
            guard size <= limit else { throw FormOmission.tooLarge }
            remaining -= size
            var data = Data(capacity: min(size, 1024 * 1024))
            while data.count < size {
                if cancelled() { throw CancellationError() }
                guard let chunk = try handle.read(upToCount: min(size - data.count, 512 * 1024)), !chunk.isEmpty else {
                    throw FormOmission.problem(.unreadable)
                }
                data.append(chunk)
            }
            guard try handle.seekToEnd() == size else { throw FormOmission.problem(.unreadable) }
            return data
        }
    }

    /// UTF-8 without control characters other than tabs and line breaks, which neither a page nor a fence can show.
    static func plainText(_ data: Data) -> String? {
        let control = CharacterSet(charactersIn: "\u{0}"..."\u{1F}").subtracting(CharacterSet(charactersIn: "\t\n\r"))
        guard let text = data.strictUTF8,
              text.rangeOfCharacter(from: control) == nil else { return nil }
        return text
    }

    /// The address in a link file that the app wrote. Nothing is fetched from it.
    static func webLink(_ data: Data) -> String? {
        struct Location: Decodable { let URL: String }

        guard let link = try? PropertyListDecoder().decode(Location.self, from: data).URL,
              Self.webURL(link) != nil else { return nil }
        return link
    }
}

/// An unresponsive file must not hold up later items. Only one outstanding read per original is allowed.
/// The one-second deadline covers opening the file and checking its identity as well as reading it.
private enum FormRead {
    typealias Answer = (source: Result<FormSource, FormOmission>, budget: FormBudget)
    private static let pending = OSAllocatedUnfairLock(initialState: Set<ShelfItem.ID>())

    static func read(_ item: ShelfItem, budget: FormBudget) -> Answer {
        let unavailable: Answer = (.failure(.problem(.unanswered)), budget)
        guard pending.withLock({ $0.insert(item.id).inserted }) else { return unavailable }
        let result = OSAllocatedUnfairLock<Answer?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        let stopped = OSAllocatedUnfairLock(initialState: false)
        DispatchQueue.global(qos: .userInitiated).async {
            var next = budget
            let read = item.readSource(within: &next) { stopped.withLock { $0 } }
            result.withLock { [next] in $0 = (read, next) }
            _ = pending.withLock { $0.remove(item.id) }
            done.signal()
        }
        let deadline = DispatchTime.now() + .seconds(1)
        while done.wait(timeout: min(deadline, .now() + .milliseconds(50))) == .timedOut {
            if Task.isCancelled || DispatchTime.now() >= deadline {
                stopped.withLock { $0 = true }
                return unavailable
            }
        }
        return result.withLock { $0 } ?? unavailable
    }
}
