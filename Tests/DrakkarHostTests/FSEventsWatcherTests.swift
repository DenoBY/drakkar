#if canImport(DrakkarHostDarwin)
    import DrakkarHostDarwin
    import DrakkarModel
    import Foundation
    import Testing

    @Suite("FSEventsWatcher", .hangGuard)
    struct FSEventsWatcherTests {
        private func temporaryFolder() throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-fs-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        @Test("Reports a file created inside the watched tree")
        func treeChanges() async throws {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let changes = FSEventsWatcher().changes(under: folder, latency: .milliseconds(50))
            let isNewFile = { @Sendable (event: FileEvent) in
                event.path.contains("/sub/new-") && event.path.hasSuffix(".txt")
            }
            let writer = Task {
                // FSEvents starts delivering a moment after the stream is created, later on a loaded machine:
                // a fresh file every 300 ms until one is seen.
                for index in 0... {
                    try await Task.sleep(for: .milliseconds(300))
                    let file = folder.appending(path: "sub/new-\(index).txt", directoryHint: .notDirectory)
                    try FileManager.default.createDirectory(
                        at: file.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try Data("x".utf8).write(to: file)
                }
            }
            var found: [FileEvent]?
            for await batch in changes where batch.contains(where: isNewFile) {
                found = batch
                break
            }
            let batch = found
            writer.cancel()
            // Under load FSEvents may report the path without the item flags (0, not `.created`). The stores
            // need only the path and whether it is a folder, so that is what the watcher must deliver.
            let event = try #require(batch?.first(where: isNewFile))
            #expect(event.flags.isSubset(of: [.created, .modified]))
            #expect(!event.flags.contains(.isDirectory))
        }
    }
#endif
