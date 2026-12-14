#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The one way an error becomes words for people.
package enum ErrorText {
    /// What an error that says nothing of its own reads as.
    package static let unknown = "Something went wrong."

    /// The words for `error`.
    ///
    /// A ``UserFacingError`` says its sentence; a file error of the system says its `strerror`, the same on every
    /// host; a cancelled task says `Cancelled.`; on the Mac an error of Foundation's own domains says its localized
    /// description. Anything else reads as ``unknown``: its type and case are no words for people.
    package static func of(_ error: any Error) -> String {
        if let error = error as? any UserFacingError { return error.sentence }
        if error is CancellationError { return "Cancelled." }
        if let code = errno(of: error) { return of(errno: code) }
        #if !canImport(FoundationEssentials)
            let bridged = error as NSError
            if bridged.domain != String(reflecting: type(of: error)) { return bridged.localizedDescription }
        #endif
        return unknown
    }

    /// The words for `errno`, such as `Permission denied`: the C library's `strerror`.
    package static func of(errno code: Int32) -> String {
        String(cString: strerror(code))
    }

    /// The `errno` a file operation's error stands for, `nil` for anything but a `POSIXError` or a `CocoaError`.
    ///
    /// A `POSIXError` gives its own, a `CocoaError` the one of its code.
    package static func errno(of error: any Error) -> Int32? {
        if let posix = error as? POSIXError { return posix.code.rawValue }
        if let cocoa = error as? CocoaError { return errnoCodes[cocoa.code.rawValue] }
        return nil
    }

    /// The `errno` each file error of Foundation stands for.
    private static let errnoCodes: [Int: Int32] = [
        CocoaError.fileNoSuchFile.rawValue: ENOENT,
        CocoaError.fileReadNoSuchFile.rawValue: ENOENT,
        CocoaError.fileReadNoPermission.rawValue: EACCES,
        CocoaError.fileWriteNoPermission.rawValue: EACCES,
        CocoaError.fileWriteOutOfSpace.rawValue: ENOSPC,
        CocoaError.fileWriteVolumeReadOnly.rawValue: EROFS,
        CocoaError.fileWriteFileExists.rawValue: EEXIST,
        CocoaError.fileReadTooLarge.rawValue: EFBIG,
        CocoaError.fileLocking.rawValue: ENOLCK,
    ]
}
