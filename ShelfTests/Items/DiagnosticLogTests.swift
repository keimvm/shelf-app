import Foundation
import Testing
@testable import Shelf

struct DiagnosticLogTests {
    @Test func anErrorLeavesOnlyItsKnownDomainsAndCodes() throws {
        let secret = "秘密の企画書 \(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(secret)
        #expect(throws: CocoaError.self) {
            do {
                try Data("x".utf8).write(to: folder.appendingPathComponent(secret))
            } catch {
                // The description that must not be logged does hold the name.
                #expect("\(error)".contains(secret) && error.localizedDescription.contains(secret))
                #expect(DiagnosticLog.codes(of: error) == "NSCocoaErrorDomain 4 < NSPOSIXErrorDomain 2")
                throw error
            }
        }
        #expect(DiagnosticLog.codes(of: POSIXError(.ENOSPC)) == "NSPOSIXErrorDomain 28")
        #expect(DiagnosticLog.codes(of: NSError(domain: NSOSStatusErrorDomain, code: -50)) == "NSOSStatusErrorDomain -50")
    }

    /// The app that promised a file makes the error itself, so any part of it can hold the name of the file.
    @Test func anErrorFromAnotherAppCannotBringTextIntoTheLog() {
        let secret = "https://example.org/秘密の企画書"
        let full = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteOutOfSpace.rawValue,
                           userInfo: [NSFilePathErrorKey: secret, NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        let outer = NSError(domain: secret, code: 7, userInfo: [NSLocalizedDescriptionKey: secret, NSUnderlyingErrorKey: full])
        #expect(DiagnosticLog.codes(of: outer) == "other 7 < NSCocoaErrorDomain 640 < NSPOSIXErrorDomain 28")
        #expect(DiagnosticLog.codes(of: NSError(domain: "NSCocoaErrorDomain " + secret, code: 1)) == "other 1")
    }

    @Test func aLongChainOfCausesIsCutOff() {
        let deep = (1...50).reduce(NSError(domain: NSPOSIXErrorDomain, code: 0)) { cause, code in
            NSError(domain: NSCocoaErrorDomain, code: code, userInfo: [NSUnderlyingErrorKey: cause])
        }
        #expect(DiagnosticLog.codes(of: deep) == "NSCocoaErrorDomain 50 < NSCocoaErrorDomain 49 < NSCocoaErrorDomain 48 < NSCocoaErrorDomain 47")
    }
}
