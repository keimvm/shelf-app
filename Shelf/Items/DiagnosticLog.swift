import Foundation
import os

/// The only way the app writes to the system log (N11). A configuration profile can show what `.private` hides, so
/// nothing made at run time gets this far: a message is a literal, and it takes only literals, numbers and error codes.
///
/// Errors stay on disk until macOS needs the room. The other levels are gone soon and leave no trace of what the user did.
struct DiagnosticLog: Sendable {
    private let logger: Logger

    init(_ category: StaticString) {
        logger = Logger(subsystem: "dev.keimvm.Shelf", category: "\(category)")
    }

    func debug(_ message: StaticString) {
        logger.debug("\(message, privacy: .public)")
    }

    func info(_ message: StaticString) {
        logger.info("\(message, privacy: .public)")
    }

    func info(_ message: StaticString, _ word: StaticString) {
        logger.info("\(message, privacy: .public): \(word, privacy: .public)")
    }

    func info(_ message: StaticString, _ words: [StaticString]) {
        let list = words.map { "\($0)" }.joined(separator: ",")
        logger.info("\(message, privacy: .public) \(words.count): \(list, privacy: .public)")
    }

    func info(_ message: StaticString, _ number: UInt) {
        logger.info("\(message, privacy: .public): \(number, privacy: .public)")
    }

    func error(_ message: StaticString) {
        logger.error("\(message, privacy: .public)")
    }

    func error(_ message: StaticString, _ error: any Error) {
        logger.error("\(message, privacy: .public): \(Self.codes(of: error), privacy: .public)")
    }

    private static let domains = [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain]

    /// The codes of an error and of what caused it, such as "NSCocoaErrorDomain 640 < NSPOSIXErrorDomain 28". The app
    /// that a promised file comes from makes its own errors, so even the domain can hold a file name.
    static func codes(of error: any Error) -> String {
        var codes: [String] = []
        var next: NSError? = error as NSError
        while let error = next, codes.count < 4 {
            codes.append("\(domains.first { $0 == error.domain } ?? "other") \(error.code)")
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return codes.joined(separator: " < ")
    }
}
