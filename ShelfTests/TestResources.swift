import Foundation
@testable import Shelf

final class TestFiles {
    let storage = makeStorage()

    static func makeStorage() -> TemporaryStorage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfTests-\(UUID().uuidString)", isDirectory: true)
        return TemporaryStorage(root: root)
    }

    deinit {
        try? FileManager.default.removeItem(at: storage.root)
    }
}

final class TestDefaults {
    private let name = "ShelfTests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}
