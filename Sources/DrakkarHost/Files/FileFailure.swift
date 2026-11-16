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

/// The words of a failed file operation, the same on every host: the C library's `strerror`, never a
/// platform's localized sentence.
enum FileFailure {
    /// The words for `errno`, such as `Permission denied`.
    static func text(errno code: Int32) -> String {
        String(cString: strerror(code))
    }

    /// The words for an error a file operation threw: a `POSIXError` or a `CocoaError` by the `errno` it
    /// stands for, anything else as it describes itself.
    static func text(of error: any Error) -> String {
        code(of: error).map { text(errno: $0) } ?? String(describing: error)
    }

    /// The `errno` a file operation's error stands for, `nil` for anything but a `POSIXError` or a `CocoaError`.
    ///
    /// A `POSIXError` gives its own, a `CocoaError` the one of its code.
    static func code(of error: any Error) -> Int32? {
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
