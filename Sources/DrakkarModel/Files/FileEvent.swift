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

    /// Whether the event may have changed `file` under a watch of its folder.
    ///
    /// One of the file's name in a folder of its folder's name, or a rescan: names, not whole paths, as a watcher may
    /// spell the folder another way, such as with `/private` on macOS.
    package func touches(_ file: URL) -> Bool {
        guard !flags.contains(.mustRescan) else { return true }
        let item = URL(filePath: path, directoryHint: .notDirectory)
        return item.lastPathComponent == file.lastPathComponent
            && item.deletingLastPathComponent().lastPathComponent
                == file.deletingLastPathComponent().lastPathComponent
    }
}

/// Watches folders without polling: FSEvents on macOS, inotify on Linux.
package protocol FolderWatcher: ProjectScoped {
    /// Streams batches of changes under `root`, coalesced over `latency`.
    ///
    /// Watching starts before the stream is returned: a change made after that comes in it. A watcher that
    /// starts later, such as one over a connection, begins its stream with one event for `root` with
    /// ``FileEvent/Flags/mustRescan`` once it watches. Watching stops when the iteration ends. Events that were
    /// lost, as when the machine's connection dropped, come as one event for `root` with `mustRescan` too.
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]>

    /// Streams batches of changes under `root` no deeper than `depth`, as ``changes(under:latency:)`` does.
    ///
    /// A watcher whose cost grows with the folders it follows, as inotify's with a watch per folder, watches no
    /// deeper; one that follows a tree at the same cost whatever its size, as FSEvents, leaves out what is deeper.
    func changes(under root: URL, latency: Duration, depth: WatchDepth) -> AsyncStream<[FileEvent]>

    /// Whether a stream can watch now. A machine out of what watching takes, such as Linux past the user's limit
    /// of inotify instances, cannot: a call that would watch is refused rather than left without changes.
    var canWatch: Bool { get }
}

extension FolderWatcher {
    /// Always.
    package var canWatch: Bool { true }

    /// The whole tree's changes, those deeper than `depth` left out.
    package func changes(under root: URL, latency: Duration, depth: WatchDepth) -> AsyncStream<[FileEvent]> {
        let tree = changes(under: root, latency: latency)
        guard case .levels = depth else { return tree }
        let rootPath = root.path(percentEncoded: false)
        return AsyncStream { continuation in
            let task = Task {
                for await events in tree {
                    let kept = events.filter { depth.covers($0, under: rootPath) }
                    if !kept.isEmpty { continuation.yield(kept) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// How deep under its root a stream of changes follows a tree.
package enum WatchDepth: Sendable, Hashable {
    /// The whole tree.
    case tree
    /// The root and what is at most this many levels below it, at least 1: 1 is the root's own entries, 2 also
    /// the entries of its folders.
    case levels(Int)

    /// How many levels below `root` the item at `path` is: 0 for the root itself, `nil` for a path outside it.
    package static func level(of path: String, under root: String) -> Int? {
        PathKey.relative(path, to: root)?.split(separator: "/").count
    }

    /// Whether a stream this deep tells `event` under `root`.
    ///
    /// A rescan always counts, and so does a path the root does not name as its own, as a watcher may give it
    /// under another name of the same folder: it is not known to be deeper.
    package func covers(_ event: FileEvent, under root: String) -> Bool {
        guard case .levels(let levels) = self, !event.flags.contains(.mustRescan),
            let level = Self.level(of: event.path, under: root)
        else { return true }
        return level <= levels
    }
}
