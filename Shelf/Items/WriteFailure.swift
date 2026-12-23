import Foundation

/// Why a file could not be written, told apart only as far as it changes what the user can do.
enum WriteFailure: Error {
    case full, refused, exists, other

    /// Looks through the underlying errors too. `FileHandle` wraps the POSIX one in a Cocoa error.
    init(_ error: any Error) {
        var next: NSError? = error as NSError
        while let error = next {
            if let reason = Self.reason(error) {
                self = reason
                return
            }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        self = .other
    }

    private static func reason(_ error: NSError) -> WriteFailure? {
        switch error.domain {
        case NSPOSIXErrorDomain:
            switch Int32(exactly: error.code) {
            case ENOSPC, EDQUOT: .full
            case EACCES, EPERM, EROFS: .refused
            case EEXIST: .exists
            default: nil
            }
        case NSCocoaErrorDomain:
            switch CocoaError.Code(rawValue: error.code) {
            case .fileWriteOutOfSpace: .full
            case .fileWriteNoPermission, .fileWriteVolumeReadOnly: .refused
            case .fileWriteFileExists: .exists
            default: nil
            }
        default: nil
        }
    }
}
