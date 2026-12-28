import Foundation
import Testing
@testable import Shelf

/// A fresh model, private files and a controllable deadline for each test.
@MainActor
class ShelfFixture {
    let files = TestFiles()
    let time = TestClock()
    let shelf: Shelf

    init() { shelf = Shelf(clock: time.clock) }
    isolated deinit { shelf.releaseAccess() }
}
