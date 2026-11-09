#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A change to a file or folder inside a watched tree.
package struct FileEvent: Codable, Sendable, Hashable {
    /// What happened to the item; several flags can come together after coalescing.
    package struct Flags: OptionSet, Codable, Sendable, Hashable {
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

/// Watches folders without polling: FSEvents on macOS, inotify on Linux.
package protocol FolderWatcher: Sendable {
    /// Streams batches of changes under `root`, coalesced over `latency`.
    ///
    /// Watching starts before the stream is returned: a change made after that comes in it. A watcher that
    /// starts later, such as one over a connection, begins its stream with one event for `root` with
    /// ``FileEvent/Flags/mustRescan`` once it watches. Watching stops when the iteration ends. Events that were
    /// lost, as when the machine's connection dropped, come as one event for `root` with `mustRescan` too.
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]>

    /// Whether a stream can watch now. A machine out of what watching takes, such as Linux past the user's limit
    /// of inotify instances, cannot: a call that would watch is refused rather than left without changes.
    var canWatch: Bool { get }
}

extension FolderWatcher {
    /// Always.
    package var canWatch: Bool { true }
}
