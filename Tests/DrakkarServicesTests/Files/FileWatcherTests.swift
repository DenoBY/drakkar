import Foundation
import Testing

@testable import DrakkarServices

@Suite("SystemFileWatcher")
struct FileWatcherTests {
    let watcher = SystemFileWatcher()

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-fs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Returns the first element of `sequence` matching `predicate`, `nil` after `limit`.
    private func first<S: AsyncSequence & Sendable>(
        in sequence: S,
        within limit: Duration,
        where predicate: @escaping @Sendable (S.Element) -> Bool
    ) async -> S.Element? where S.Element: Sendable {
        await withTaskGroup(of: S.Element?.self) { group in
            group.addTask {
                do {
                    for try await element in sequence where predicate(element) {
                        return element
                    }
                } catch {
                    return nil
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    @Test("Reports a file created inside the watched tree")
    func treeChanges() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let changes = watcher.changes(under: folder, latency: .milliseconds(50))
        let writer = Task {
            // FSEvents starts delivering a moment after the stream is created.
            try await Task.sleep(for: .milliseconds(300))
            try Data("x".utf8).write(
                to: folder.appending(path: "sub/new.txt", directoryHint: .notDirectory).creatingFolder()
            )
        }
        let batch = await first(in: changes, within: .seconds(10)) { batch in
            batch.contains { $0.path.hasSuffix("/sub/new.txt") }
        }
        try await writer.value
        let event = try #require(batch?.first { $0.path.hasSuffix("/sub/new.txt") })
        #expect(event.flags.contains(.created))
        #expect(!event.flags.contains(.isDirectory))
    }

    @Test("Follows a growing file from an offset and notices truncation")
    func appends() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "session.jsonl")
        try Data("old\nnew1\n".utf8).write(to: file)

        var iterator = watcher.appends(to: file, from: 4).makeAsyncIterator()
        #expect(try await iterator.next() == .appended(Data("new1\n".utf8), offset: 4))

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("new2\n".utf8))
        try handle.close()
        #expect(try await iterator.next() == .appended(Data("new2\n".utf8), offset: 9))

        try Data("r\n".utf8).write(to: file)
        var rest: [FileAppend] = []
        while rest.count < 2, let next = try await iterator.next() {
            rest.append(next)
        }
        #expect(rest.first == .truncated || rest.contains(.appended(Data("r\n".utf8), offset: 0)))
    }

    @Test("A missing file is a typed error")
    func missingFile() async {
        let stream = watcher.appends(to: URL(filePath: "/nonexistent/drakkar.jsonl"), from: 0)
        await #expect(throws: FileWatchError.self) {
            for try await _ in stream {}
        }
    }
}

extension URL {
    fileprivate func creatingFolder() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}
