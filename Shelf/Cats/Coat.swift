/// The fur of a cat. The black one has what is at hand, and the others tell the workspaces apart (F33).
enum Coat: String, Codable, CaseIterable, Sendable {
    case kuro, chatora, mike, hachiware, shiro, saba

    /// The one that the fewest of the workspaces have.
    static func next(besides taken: [Coat]) -> Coat {
        func count(_ coat: Coat) -> Int { taken.count { $0 == coat } }
        return allCases.filter { $0 != .kuro }.min { count($0) < count($1) } ?? .chatora
    }
}
