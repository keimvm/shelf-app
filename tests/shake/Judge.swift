import Foundation
@testable import Shelf

/// Thresholds as plain values. In this module they take the place of the product's type for ShakeDetector.swift,
/// which is compiled here unchanged. The `Shelf` module holds the product's thresholds.
struct ShakeSensitivity: Codable {
    static let standard = Self(.standard)

    var requiredReversals: Int
    var minimumSegmentLength: CGFloat
    var timeWindow: TimeInterval
    var reversalAngle: Double

    init(_ level: Shelf.ShakeSensitivity) {
        requiredReversals = level.requiredReversals
        minimumSegmentLength = level.minimumSegmentLength
        timeWindow = level.timeWindow
        reversalAngle = level.reversalAngle
    }

    func with<Value>(_ key: WritableKeyPath<Self, Value>, _ value: Value) -> Self {
        var copy = self
        copy[keyPath: key] = value
        return copy
    }
}

struct Path {
    let samples: [(point: CGPoint, time: TimeInterval)]

    init(_ points: [[Double]]) {
        samples = points.map { (CGPoint(x: $0[0], y: $0[1]), $0[2]) }
    }

    /// The sample that completes a shake.
    func shake(_ thresholds: ShakeSensitivity) -> Int? {
        var detector = ShakeDetector(sensitivity: thresholds)
        return samples.firstIndex { detector.add($0.point, at: $0.time) }
    }
}

/// How far each threshold can move, with the others fixed, before the answer changes.
struct Result: Encodable {
    var shake: Int?
    /// The most reversals that could have been required.
    var reversals: Int
    /// After a shake, the longest segment that still gives one. Otherwise the longest one that would have.
    var length: CGFloat?
    /// The shortest time window that gives a shake.
    var window: TimeInterval?

    init(_ path: Path, _ thresholds: ShakeSensitivity) {
        func shakes<Value>(_ key: WritableKeyPath<ShakeSensitivity, Value>, _ value: Value) -> Bool {
            path.shake(thresholds.with(key, value)) != nil
        }
        shake = path.shake(thresholds)
        reversals = 0
        while shakes(\.requiredReversals, reversals + 1) { reversals += 1 }

        let length = thresholds.minimumSegmentLength
        if shake != nil {
            var longest = length
            while shakes(\.minimumSegmentLength, longest + 1) { longest += 1 }
            self.length = longest
        } else {
            self.length = stride(from: length - 1, through: 1, by: -1).first { shakes(\.minimumSegmentLength, $0) }
        }

        var long = (path.samples.last?.time ?? 0) - (path.samples.first?.time ?? 0) + 0.001
        guard shakes(\.timeWindow, long) else { return }
        // Widening the window never undoes a shake.
        var short = 0.0
        while long - short > 0.0005 {
            let middle = (short + long) / 2
            if shakes(\.timeWindow, middle) { long = middle } else { short = middle }
        }
        window = long
    }
}

struct Input: Decodable {
    struct Candidate: Decodable {
        var of: String
        var reversals: Int
        var length: CGFloat
        var window: TimeInterval
    }

    var paths: [[[Double]]]
    var candidates: [Candidate]
}

struct Output: Encodable {
    struct Setting: Encodable {
        var name: String
        var title: String
        var thresholds: ShakeSensitivity
    }

    var settings: [Setting]
    /// For each path, a result for each setting.
    var results: [[Result]]
}

@main
struct Judge {
    static func main() throws {
        let input = try JSONDecoder().decode(Input.self, from: FileHandle.standardInput.readToEnd() ?? Data())
        var settings = Shelf.ShakeSensitivity.allCases.map {
            Output.Setting(name: $0.rawValue, title: $0.title, thresholds: ShakeSensitivity($0))
        }
        for candidate in input.candidates {
            guard let level = Shelf.ShakeSensitivity(rawValue: candidate.of) else {
                throw CocoaError(.coderInvalidValue)
            }
            var thresholds = ShakeSensitivity(level)
            thresholds.requiredReversals = candidate.reversals
            thresholds.minimumSegmentLength = candidate.length
            thresholds.timeWindow = candidate.window
            settings.append(.init(name: candidate.of, title: level.title, thresholds: thresholds))
        }
        let results = input.paths.map { points in
            let path = Path(points)
            return settings.map { Result(path, $0.thresholds) }
        }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(Output(settings: settings, results: results)))
    }
}
