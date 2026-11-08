import DrakkarModel
import Foundation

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

/// Watches folders and growing files without polling: the app's own data, such as sessions and automations.
package protocol FileWatcher: FolderWatcher {
    /// Streams bytes appended to `file` from `offset` on, starting with what is already there.
    ///
    /// The stream ends when the file is deleted or renamed, or when the iteration ends.
    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error>
}
