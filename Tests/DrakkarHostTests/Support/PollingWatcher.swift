import DrakkarModel
import Foundation

/// A ``FolderWatcher`` that compares the tree with its last look every few milliseconds: the folder watcher of
/// the platform the tests give the engine where the system's own is not at hand.
struct PollingWatcher: FolderWatcher {
    var interval: Duration = .milliseconds(50)

    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        // The first look is taken before the stream is returned: a change made after it comes in the stream.
        let first = Self.look(at: root)
        return AsyncStream { continuation in
            let task = Task {
                var seen = first
                while !Task.isCancelled {
                    try? await Task.sleep(for: max(interval, latency))
                    let now = Self.look(at: root)
                    var events: [FileEvent] = []
                    for (path, state) in now where seen[path] != state {
                        let flags: FileEvent.Flags = seen[path] == nil ? .created : .modified
                        events.append(FileEvent(path: path, flags: state.isFolder ? flags.union(.isDirectory) : flags))
                    }
                    for (path, state) in seen where now[path] == nil {
                        events.append(
                            FileEvent(path: path, flags: state.isFolder ? [.removed, .isDirectory] : .removed)
                        )
                    }
                    seen = now
                    if !events.isEmpty { continuation.yield(events) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct ItemState: Equatable {
        var isFolder: Bool
        var size: Int
        var modified: Date?
    }

    private static func look(at root: URL) -> [String: ItemState] {
        var items: [String: ItemState] = [:]
        let base = root.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        for path in FileManager.default.subpaths(atPath: base) ?? [] {
            let full = prefix + path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: full) else { continue }
            items[full] = ItemState(
                isFolder: attributes[.type] as? FileAttributeType == .typeDirectory,
                size: (attributes[.size] as? NSNumber)?.intValue ?? 0,
                modified: attributes[.modificationDate] as? Date
            )
        }
        return items
    }
}
