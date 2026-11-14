#if canImport(DrakkarHostDarwin)
    import DrakkarHostDarwin
    import DrakkarModel
    import DrakkarTestSupport
    import Foundation
    import Testing

    @Suite("FSEventsWatcher", .hangGuard)
    struct FSEventsWatcherTests {
        private func temporaryFolder() throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-fs-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        @Test("Reports a file created inside the watched tree right after the watch began")
        func treeChanges() async throws {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let changes = FSEventsWatcher().changes(under: folder, latency: .milliseconds(50))
            // At once: FSEvents starts delivering a moment later, and what changed meanwhile comes from its history.
            let file = folder.appending(path: "sub/new.txt", directoryHint: .notDirectory)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("x".utf8).write(to: file)
            var found: [FileEvent]?
            for await batch in changes where batch.contains(where: { $0.path.hasSuffix("/sub/new.txt") }) {
                found = batch
                break
            }
            // Under load FSEvents may report the path without the item flags (0, not `.created`). The stores
            // need only the path and whether it is a folder, so that is what the watcher must deliver.
            let event = try #require(found?.first(where: { $0.path.hasSuffix("/sub/new.txt") }))
            #expect(event.flags.isSubset(of: [.created, .modified]))
            #expect(!event.flags.contains(.isDirectory))
            #expect(found?.allSatisfy { !$0.path.isEmpty } == true)
        }
    }
#endif
