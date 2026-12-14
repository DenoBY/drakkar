#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// New content of a file that is being appended to.
package enum FileAppend: Sendable, Hashable {
    /// Bytes added at `offset`.
    case appended(Data, offset: UInt64)
    /// The file got shorter than what was read; reading starts again from offset 0.
    case truncated
}

/// Why a file cannot be followed.
package enum FileWatchError: Error, Sendable, Hashable {
    case cannotOpen(path: String, errno: Int32)
    case readFailed(path: String, reason: String)
}

extension FileWatchError: UserFacingError {
    package var sentence: String {
        switch self {
        case .cannotOpen(_, let code): ErrorText.of(errno: code)
        case .readFailed(_, let reason): reason
        }
    }
}

/// Follows files that grow, such as a live session's transcript.
package protocol FileFollower: Sendable {
    /// Streams bytes appended to `file` from `offset` on, starting with what is already there.
    ///
    /// The stream fails with ``FileWatchError`` when the file cannot be opened, and ends when it is deleted
    /// or renamed, or when the iteration ends.
    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error>
}
