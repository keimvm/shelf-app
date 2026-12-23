import Foundation

enum Device: String, Codable, CaseIterable {
    case mouse, trackpad, threeFinger

    var title: String {
        switch self {
        case .mouse: "マウス"
        case .trackpad: "トラックパッド（押し込んでドラッグ）"
        case .threeFinger: "トラックパッド（3 本指でドラッグ）"
        }
    }
}

enum Operation: String, Codable, CaseIterable {
    case shake, far, small, reorder, compare, search, edge
}

struct Trial: Codable {
    var device: Device
    var operation: Operation
    var movement: Movement
}

/// The trials made so far, saved after each one as a line of JSON.
@MainActor
final class Session {
    /// Two rounds of the ordinary drags with a call after nearly every one, so that neither becomes a rhythm.
    static let order: [Operation] = {
        let round = Operation.allCases.filter { $0 != .shake }.flatMap { [$0, .shake] }.dropLast()
        return Array(round + round)
    }()

    private let file: URL
    private(set) var trials: [Trial] = []
    private(set) var device = Device.mouse
    private(set) var step = 0

    init(file: URL) {
        self.file = file
    }

    /// Nil once every drag of the current device and display has been made.
    var operation: Operation? { step < Self.order.count ? Self.order[step] : nil }

    func begin(with device: Device) {
        self.device = device
        step = 0
    }

    func record(_ movement: Movement) throws {
        guard let operation else { return }
        try save(trials + [Trial(device: device, operation: operation, movement: movement)])
        step += 1
    }

    var canRedo: Bool { step > 0 }

    /// Drops the last trial, so that it can be made again.
    func redo() throws {
        guard canRedo else { return }
        try save(Array(trials.dropLast()))
        step -= 1
    }

    private func save(_ trials: [Trial]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let lines = try trials.map { try encoder.encode($0) + Data("\n".utf8) }
        try Data(lines.joined()).write(to: file, options: .atomic)
        self.trials = trials
    }
}
