import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

/// A growing file followed through the platform's watcher of its folder, as a live transcript is.
@Suite("Following a growing file", .hangGuard)
struct WatchedFileFollowerTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "follow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    @Test(
        "What is there from the offset comes first, then each append; a shorter file starts again; a removed one ends"
    )
    func followsAppendsTruncationAndRemoval() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "s.jsonl")
        try Data("one\ntwo\n".utf8).write(to: file)
        let follower = InProcessHost.systemPlatform.follower
        var appends = follower.appends(to: file, from: 4).makeAsyncIterator()
        #expect(try await appends.next() == .appended(Data("two\n".utf8), offset: 4))

        try append("three\n", to: file)
        #expect(try await appends.next() == .appended(Data("three\n".utf8), offset: 8))

        try FileHandle(forWritingTo: file).truncate(atOffset: 0)
        #expect(try await appends.next() == .truncated)
        try append("new\n", to: file)
        #expect(try await appends.next() == .appended(Data("new\n".utf8), offset: 0))

        try FileManager.default.removeItem(at: file)
        #expect(try await appends.next() == nil)
    }

    @Test("What a program appends to a file it keeps open comes as it is written")
    func followsAFileKeptOpen() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "s.jsonl")
        try Data("prompt\n".utf8).write(to: file)
        let kept = try FileHandle(forWritingTo: file)
        defer { try? kept.close() }
        try kept.seekToEnd()
        var appends = InProcessHost.systemPlatform.follower.appends(to: file, from: 0).makeAsyncIterator()
        #expect(try await appends.next() == .appended(Data("prompt\n".utf8), offset: 0))
        try kept.write(contentsOf: Data("answer\n".utf8))
        #expect(try await appends.next() == .appended(Data("answer\n".utf8), offset: 7))
        try kept.write(contentsOf: Data("more\n".utf8))
        #expect(try await appends.next() == .appended(Data("more\n".utf8), offset: 14))
    }

    @Test("What is appended while the folder's watch starts is read with what was there, though no change comes")
    func appendWhileTheWatchStarts() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "s.jsonl")
        try Data("one\n".utf8).write(to: file)
        let watcher = AppendingWatcher { try? append("late\n", to: file) }
        var appends = WatchedFileFollower(watcher: watcher).appends(to: file, from: 0).makeAsyncIterator()
        #expect(try await appends.next() == .appended(Data("one\nlate\n".utf8), offset: 0))
    }

    @Test("A file that is not there fails to be followed")
    func missingFile() async throws {
        let follower = InProcessHost.systemPlatform.follower
        var appends = follower.appends(to: URL(filePath: "/nonexistent/drakkar.jsonl"), from: 0).makeAsyncIterator()
        await #expect(throws: FileWatchError.self) { _ = try await appends.next() }
    }
}

/// A watcher that tells of no change: it runs `starting` as its watch starts, as an agent's append would land then.
private struct AppendingWatcher: FolderWatcher {
    let starting: @Sendable () -> Void

    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        starting()
        return AsyncStream { _ in }
    }
}
