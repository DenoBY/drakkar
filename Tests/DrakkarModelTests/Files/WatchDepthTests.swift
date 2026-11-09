import DrakkarModel
import Foundation
import Testing

/// How deep a stream of changes follows a tree, for a watcher that follows whole trees and leaves out the rest.
struct WatchDepthTests {
    /// A watcher of whole trees that tells what it is given.
    private struct Telling: FolderWatcher {
        let batches: [[FileEvent]]

        func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
            AsyncStream { continuation in
                for batch in batches { continuation.yield(batch) }
                continuation.finish()
            }
        }
    }

    @Test("A path's level counts the folders below the root, a trailing slash aside; outside the root it has none")
    func levels() {
        #expect(WatchDepth.level(of: "/w/repo", under: "/w/repo/") == 0)
        #expect(WatchDepth.level(of: "/w/repo/ws-1", under: "/w/repo") == 1)
        #expect(WatchDepth.level(of: "/w/repo/ws-1/.git/", under: "/w/repo") == 2)
        #expect(WatchDepth.level(of: "/w/repository", under: "/w/repo") == nil)
        #expect(WatchDepth.level(of: "/a", under: "/") == 1)
    }

    @Test("A stream a level deep keeps its root's entries, rescans and paths it cannot place; deeper ones go")
    func filtered() async {
        let watcher = Telling(batches: [
            [FileEvent(path: "/w/repo/ws-1/node_modules/a", flags: .created)],
            [
                FileEvent(path: "/w/repo/ws-1", flags: .created),
                FileEvent(path: "/w/repo/ws-1/src", flags: .modified),
                FileEvent(path: "/private/w/repo/ws-2", flags: .created),
                FileEvent(path: "/w/repo/ws-1/src/deep", flags: .mustRescan),
            ],
        ])
        var told: [String] = []
        for await batch in watcher.changes(under: URL(filePath: "/w/repo"), latency: .zero, depth: .levels(1)) {
            told += batch.map(\.path)
        }
        #expect(told == ["/w/repo/ws-1", "/private/w/repo/ws-2", "/w/repo/ws-1/src/deep"])
        var whole = 0
        for await batch in watcher.changes(under: URL(filePath: "/w/repo"), latency: .zero, depth: .tree) {
            whole += batch.count
        }
        #expect(whole == 5)
    }
}
