import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("SystemFileWatcher", .hangGuard)
struct FileWatcherTests {
    let watcher = SystemFileWatcher(folders: NoFolders())

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-fs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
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

    @Test("The followed file is not handed to the programs this process starts")
    func closedOnExec() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "session.jsonl")
        try Data("line\n".utf8).write(to: file)
        let resolved = try #require(realpath(file.path(percentEncoded: false), nil))
        defer { free(resolved) }
        let path = String(cString: resolved)

        var iterator = watcher.appends(to: file, from: 0).makeAsyncIterator()
        #expect(try await iterator.next() == .appended(Data("line\n".utf8), offset: 0))

        let descriptors = (0..<getdtablesize()).filter { descriptor in
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return false }
            return String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8) == path
        }
        #expect(!descriptors.isEmpty)
        #expect(descriptors.allSatisfy { fcntl($0, F_GETFD) & FD_CLOEXEC != 0 })
    }

    @Test("A missing file is a typed error")
    func missingFile() async {
        let stream = watcher.appends(to: URL(filePath: "/nonexistent/drakkar.jsonl"), from: 0)
        await #expect(throws: FileWatchError.self) {
            for try await _ in stream {}
        }
    }
}

/// A folder watcher that reports nothing: these tests follow single files.
private struct NoFolders: FolderWatcher {
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        AsyncStream { $0.finish() }
    }
}
