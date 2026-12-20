import AppKit

extension HotKey {
    /// Services use a character and modifier prefixes, not a Carbon key code.
    @MainActor
    var finderServiceEquivalent: String? {
        guard isValid, let key = keyEquivalent, key.utf8.count == 1,
              key.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        var prefix = ""
        if modifiers.contains(.shift) { prefix += "$" }
        if modifiers.contains(.control) { prefix += "^" }
        if modifiers.contains(.option) { prefix += "~" }
        if modifiers.contains(.command) { prefix += "@" }
        return prefix + (modifiers.contains(.shift) ? key.uppercased() : key.lowercased())
    }
}

/// The service owns the shortcut. The only action hands Finder's selection to the signed helper.
@MainActor
struct FinderWorkflow {
    let helperURL: URL
    let identifier: String
    let menuTitle: String

    enum Error: LocalizedError {
        case unsupportedShortcut
        case unrecognized
        case helperMoved(URL)

        var errorDescription: String? {
            switch self {
            case .unsupportedShortcut: "Finder 用には英字か数字に ⌃・⌥・⌘ のいずれかを組み合わせてください。"
            case .unrecognized: "同名のサービスが変更されています。内容を確認し、別の場所に移してから再設定してください。"
            case .helperMoved: "Okineko の場所が変わりました。「一般」を開き直してください。"
            }
        }
    }

    func install(at url: URL, hotKey: HotKey) throws {
        let info = try service(hotKey)
        let action = try document(for: helperURL)
        guard url.isFileURL, url.pathExtension == "workflow" else { throw Error.unrecognized }
        // Only the new package is in the sandbox grant. Never replace an existing selection.
        guard mkdir(url.path, 0o700) == 0 else { throw Self.failure }
        let created = FileIdentity(url)
        do {
            try withContents(at: url, create: true) { directory in
                try directory.create("document.wflow", data: action)
                do {
                    try directory.create("Info.plist", data: info)
                } catch {
                    if (try? directory.read("document.wflow")) == action { unlinkat(directory.fd, "document.wflow", 0) }
                    throw error
                }
            }
        } catch {
            if let created, FileIdentity(url) == created {
                rmdir(url.appendingPathComponent("Contents").path)
                rmdir(url.path)
            }
            throw error
        }
    }

    func read(at url: URL) throws -> HotKey? {
        try withContents(at: url) { try validate($0).hotKey }
    }

    func update(at url: URL, hotKey: HotKey?) throws {
        let replacement = try service(hotKey)
        try withContents(at: url) { directory in
            let current = try validate(directory)
            try directory.replace("Info.plist", matching: current.info, with: replacement)
        }
    }

    func relocate(at url: URL) throws {
        try withContents(at: url) { directory in
            let current = try validate(directory, allowMove: true)
            try directory.replace("document.wflow", matching: current.action, with: document(for: helperURL))
        }
    }

    private func service(_ key: HotKey?) throws -> Data {
        var entry: [String: Any] = [
            "NSMessage": "runWorkflowAsService",
            "NSMenuItem": ["default": menuTitle],
            "NSSendFileTypes": ["public.item"],
            "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.finder"],
        ]
        var info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleName": menuTitle,
            "CFBundlePackageType": "BNDL", "CFBundleVersion": "1",
        ]
        if let key {
            guard let equivalent = key.finderServiceEquivalent else { throw Error.unsupportedShortcut }
            entry["NSKeyEquivalent"] = ["default": equivalent]
            info["OkinekoKeyCode"] = Int(key.keyCode)
            info["OkinekoModifiers"] = key.modifiers.rawValue
        }
        info["NSServices"] = [entry]
        return try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    }

    private func document(for helper: URL) throws -> Data {
        let action: [String: Any] = [
            "ActionBundlePath": "/System/Library/Automator/Open Finder Items.action",
            "ActionName": "Open Finder Items",
            "BundleIdentifier": "com.apple.Automator.OpenFinderItems",
            "ActionParameters": ["appPath": helper.path],
            "AMAccepts": ["Container": "List", "Optional": false, "Types": ["com.apple.cocoa.path"]],
            "AMProvides": ["Container": "List", "Types": ["com.apple.cocoa.path"]],
        ]
        let metadata: [String: Any] = [
            "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
            "serviceApplicationBundleID": "com.apple.finder",
            "serviceInputTypeIdentifier": "com.apple.Automator.fileSystemObject",
            "serviceOutputTypeIdentifier": "com.apple.Automator.nothing",
            "serviceProcessesInput": 0,
        ]
        let document: [String: Any] = [
            "AMDocumentVersion": "2", "actions": [["action": action]],
            "connectors": [:], "workflowMetaData": metadata,
        ]
        return try PropertyListSerialization.data(fromPropertyList: document, format: .xml, options: 0)
    }

    /// Never load a workflow to inspect it. Require both property lists to match our own output,
    /// including the action count, target, and service scope, before enabling or editing it.
    private func validate(_ directory: Contents, allowMove: Bool = false) throws -> (hotKey: HotKey?, info: Data, action: Data) {
        // A workflow may also have a document in Contents/Resources. We never generate one there.
        var resources = stat()
        guard fstatat(directory.fd, "Resources", &resources, AT_SYMLINK_NOFOLLOW) < 0, errno == ENOENT else {
            throw Error.unrecognized
        }
        let info = try directory.read("Info.plist")
        let action = try directory.read("document.wflow")
        guard let fields = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let workflow = try PropertyListSerialization.propertyList(from: action, format: nil) as? [String: Any],
              let actions = workflow["actions"] as? [[String: [String: Any]]],
              let parameters = actions.first?["action"]?["ActionParameters"] as? [String: String],
              let path = parameters["appPath"], path.hasPrefix("/") else { throw Error.unrecognized }
        let oldHelper = URL(fileURLWithPath: path, isDirectory: true)
        var hotKey: HotKey?
        if let code = fields["OkinekoKeyCode"] as? UInt16, let flags = fields["OkinekoModifiers"] as? UInt {
            hotKey = HotKey(keyCode: code, modifiers: NSEvent.ModifierFlags(rawValue: flags))
        }
        guard oldHelper.lastPathComponent == helperURL.lastPathComponent,
              try document(for: oldHelper) == action, try service(hotKey) == info else { throw Error.unrecognized }
        if !allowMove, path != helperURL.path { throw Error.helperMoved(oldHelper) }
        return (hotKey, info, action)
    }

    private static var failure: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private func withContents<T>(at url: URL, create: Bool = false, _ body: (Contents) throws -> T) throws -> T {
        guard url.isFileURL, url.pathExtension == "workflow" else { throw Error.unrecognized }
        let flags = O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC
        let package = open(url.path, flags)
        guard package >= 0 else { throw Self.failure }
        defer { close(package) }
        if create, mkdirat(package, "Contents", 0o700) != 0 { throw Self.failure }
        let fd = openat(package, "Contents", flags)
        guard fd >= 0 else { throw Self.failure }
        defer { close(fd) }
        return try body(Contents(fd: fd))
    }

    /// Keep edits relative to the opened Contents directory, even if the package is moved.
    @MainActor
    private struct Contents {
        let fd: Int32

        func read(_ name: String) throws -> Data {
            let file = openat(fd, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard file >= 0 else { throw FinderWorkflow.failure }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            var info = stat()
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  let data = try handle.read(upToCount: 16_384), data.count == info.st_size else { throw Error.unrecognized }
            return data
        }

        func create(_ name: String, data: Data) throws {
            let file = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw FinderWorkflow.failure }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
            } catch {
                unlinkat(fd, name, 0)
                throw error
            }
        }

        func replace(_ name: String, matching expected: Data, with replacement: Data) throws {
            let pending = ".\(UUID().uuidString)"
            try create(pending, data: replacement)
            do {
                guard try read(name) == expected else { throw Error.unrecognized }
                guard renameat(fd, pending, fd, name) == 0 else { throw FinderWorkflow.failure }
            } catch {
                unlinkat(fd, pending, 0)
                throw error
            }
        }
    }
}
