import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

/// `drakkar-host log --follow` on a file the test writes, its lines read from a pipe.
@Suite(.hangGuard)
struct LogFollowerTests {
    /// What the follower wrote to its pipe so far.
    private final class Shown: Sendable {
        private let reading: Int32
        private let text = Mutex("")

        init(reading: Int32) {
            self.reading = reading
            _ = fcntl(reading, F_SETFL, fcntl(reading, F_GETFL) | O_NONBLOCK)
        }

        var value: String {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(reading, &buffer, buffer.count)
                guard count > 0 else { break }
                text.withLock { $0 += String(bytes: buffer[..<count], encoding: .utf8) ?? "" }
            }
            return text.withLock { $0 }
        }
    }

    private static func append(_ text: String, to path: String) throws {
        let file = try #require(FileHandle(forWritingAtPath: path))
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data(text.utf8))
    }

    private struct Following {
        let shown: Shown
        let task: Task<Int32, Never>
        let close: () -> Void
    }

    private static func follow(_ path: String) throws -> Following {
        var ends: [Int32] = [-1, -1]
        try #require(pipe(&ends) == 0)
        let (reading, writing) = (ends[0], ends[1])
        let task = Task {
            await LogFollower.run(
                path: path,
                watcher: InotifyWatcher(log: .silent),
                utcOffset: { _ in 0 },
                output: writing
            )
        }
        return Following(shown: Shown(reading: reading), task: task) {
            close(reading)
            close(writing)
        }
    }

    @Test func aFileMadeLaterIsFollowedThroughItsRotationAndTruncation() async throws {
        let folder = try TempFolder()
        let path = folder.url.appending(path: "logs/host.log").path(percentEncoded: false)
        let following = try Self.follow(path)
        let (shown, task, close) = (following.shown, following.task, following.close)
        defer { close() }

        try folder.write("one\ntwo\n", to: "logs/host.log")
        #expect(await eventually { shown.value == "one\ntwo\n" })
        try Self.append("thr", to: path)
        try Self.append("ee\nlast", to: path)
        #expect(await eventually { shown.value == "one\ntwo\nthree\n" })

        try FileManager.default.moveItem(atPath: path, toPath: path + ".1")
        try folder.write("new\nlonger line\n", to: "logs/host.log")
        #expect(await eventually { shown.value == "one\ntwo\nthree\nlast\nnew\nlonger line\n" })

        try folder.write("cut\n", to: "logs/host.log")
        #expect(await eventually { shown.value == "one\ntwo\nthree\nlast\nnew\nlonger line\ncut\n" })

        task.cancel()
        #expect(await task.value == 0)
    }

    @Test func aFileThereAlreadyShowsItsLastLinesFirst() async throws {
        let folder = try TempFolder()
        let lines = (1...(LogFollower.lastLines + 50)).map { "line \($0)\n" }
        let file = try folder.write(lines.joined(), to: "host.log")
        let following = try Self.follow(file.path(percentEncoded: false))
        let (shown, task, close) = (following.shown, following.task, following.close)
        defer { close() }

        #expect(await eventually { shown.value == lines.suffix(LogFollower.lastLines).joined() })
        try Self.append("next\n", to: file.path(percentEncoded: false))
        #expect(await eventually { shown.value == (lines.suffix(LogFollower.lastLines) + ["next\n"]).joined() })

        task.cancel()
        #expect(await task.value == 0)
    }
}
