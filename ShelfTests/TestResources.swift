import Foundation
@testable import Shelf

final class TestFiles {
    let storage = makeStorage()

    static func makeStorage() -> TemporaryStorage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfTests-\(UUID().uuidString)", isDirectory: true)
        return TemporaryStorage(root: root)
    }

    deinit {
        storage.removeAll()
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
