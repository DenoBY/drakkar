import Foundation

/// A change to a file or folder inside a watched tree.
package struct FileEvent: Sendable, Hashable {
    /// What happened to the item; several flags can come together after coalescing.
    package struct Flags: OptionSet, Sendable, Hashable {
        package let rawValue: UInt32

        package init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        package static let created = Flags(rawValue: 1 << 0)
        package static let removed = Flags(rawValue: 1 << 1)
        package static let renamed = Flags(rawValue: 1 << 2)
        package static let modified = Flags(rawValue: 1 << 3)
        package static let isDirectory = Flags(rawValue: 1 << 4)
        /// Events were dropped; everything under `path` has to be read again.
        package static let mustRescan = Flags(rawValue: 1 << 5)
    }

    /// Absolute path of the item.
    package var path: String
    package var flags: Flags

    package init(path: String, flags: Flags) {
        self.path = path
        self.flags = flags
    }
}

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

/// Watches folders and growing files without polling.
package protocol FileWatcher: Sendable {
    /// Streams batches of changes under `root`, coalesced over `latency`.
    ///
    /// Watching stops when the iteration ends.
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]>

    /// Streams bytes appended to `file` from `offset` on, starting with what is already there.
    ///
    /// The stream ends when the file is deleted or renamed, or when the iteration ends.
    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error>
}
