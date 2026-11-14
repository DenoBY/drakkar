import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Glibc
import Synchronization
import Testing

@testable import DrakkarHostLinux

/// How a Linux host follows folders: inotify, a watch a folder.
@Suite(.hangGuard)
struct InotifyWatcherTests {
    let folder: URL
    let watcher = InotifyWatcher(log: NoLog())

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "inotify-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appending(path: "a/b"), withIntermediateDirectories: true)
    }

    func path(_ relative: String) -> String { folder.appending(path: relative).path }

    func write(_ relative: String) throws {
        let file = folder.appending(path: relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
    }

    /// The events of `changes` until one matches `found`.
    func events(
        in changes: AsyncStream<[FileEvent]>,
        until found: (FileEvent) -> Bool
    ) async -> [FileEvent] {
        var seen: [FileEvent] = []
        for await batch in changes {
            seen += batch
            if batch.contains(where: found) { break }
        }
        return seen
    }

    @Test func changeDeepInTheTreeRightAfterTheStreamIsTold() async throws {
        let changes = watcher.changes(under: folder, latency: .milliseconds(20))
        try write("a/b/c.txt")
        let seen = await events(in: changes) { $0.path == path("a/b/c.txt") }
        #expect(seen.first { $0.path == path("a/b/c.txt") }?.flags.contains(.created) == true)
        #expect(!seen.contains { $0.flags.contains(.mustRescan) })
    }

    @Test func streamOfOneLevelWatchesItsRootAloneAndTellsOnlyItsEntries() async throws {
        let changes = watcher.changes(under: folder, latency: .milliseconds(10), depth: .levels(1))
        #expect(watcher.watchCount == 1)
        try write("a/b/deep.txt")
        try write("top.txt")
        let seen = await events(in: changes) { $0.path == path("top.txt") }
        #expect(!seen.contains { $0.path == path("a/b/deep.txt") })
    }

    @Test func streamOfTwoLevelsWatchesTheFoldersOfItsRootButNotDeeper() async throws {
        let changes = watcher.changes(under: folder, latency: .milliseconds(10), depth: .levels(2))
        // The root and a; b is at the last level, told but not watched.
        #expect(watcher.watchCount == 2)
        try FileManager.default.createDirectory(at: folder.appending(path: "c/d/e"), withIntermediateDirectories: true)
        let seen = await events(in: changes) { $0.path == path("c/d") }
        #expect(!seen.contains { $0.path == path("c/d/e") })
        #expect(watcher.watchCount == 3)
    }

    @Test func whatANewFolderGetsAtOnceIsToldAndItsLaterChangesToo() async throws {
        let changes = watcher.changes(under: folder, latency: .milliseconds(20))
        // Made faster than a watch of each new folder could be added: the folders' contents are read when added.
        try write("new/deeper/first.txt")
        let first = await events(in: changes) { $0.path == path("new/deeper/first.txt") }
        #expect(first.contains { $0.path == path("new") && $0.flags.contains(.isDirectory) })
        try write("new/deeper/second.txt")
        let second = await events(in: changes) { $0.path == path("new/deeper/second.txt") }
        #expect(second.last { $0.path == path("new/deeper/second.txt") }?.flags.contains(.created) == true)
    }

    @Test func removalAndRenameAreTold() async throws {
        try write("a/old.txt")
        try write("a/gone.txt")
        let changes = watcher.changes(under: folder, latency: .milliseconds(20))
        try FileManager.default.moveItem(atPath: path("a/old.txt"), toPath: path("a/new.txt"))
        try FileManager.default.removeItem(atPath: path("a/gone.txt"))
        let seen = await events(in: changes) { $0.path == path("a/gone.txt") }
        #expect(seen.contains { $0.path == path("a/old.txt") && $0.flags.contains(.renamed) })
        #expect(seen.contains { $0.path == path("a/gone.txt") && $0.flags.contains(.removed) })
    }

    @Test func folderMovedOutOfTheTreeIsNoLongerFollowed() async throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "inotify-out-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: outside) }
        let changes = watcher.changes(under: folder, latency: .milliseconds(20))
        try FileManager.default.moveItem(atPath: path("a"), toPath: outside.path)
        try Data("x".utf8).write(to: outside.appending(path: "b/out.txt"))
        try write("marker.txt")
        let seen = await events(in: changes) { $0.path == path("marker.txt") }
        #expect(seen.contains { $0.path == path("a") && $0.flags.contains(.renamed) })
        #expect(!seen.contains { $0.path.hasSuffix("out.txt") })
    }

    @Test func missingRootIsWaitedForAndComesAsARescan() async throws {
        let root = folder.appending(path: "later/root")
        let changes = watcher.changes(under: root, latency: .milliseconds(20))
        try write("later/root/file.txt")
        let seen = await events(in: changes) { $0.path == root.path && $0.flags.contains(.mustRescan) }
        #expect(seen.allSatisfy { $0.path.hasPrefix(root.path) })
        try write("later/root/after.txt")
        let after = await events(in: changes) { $0.path == root.appending(path: "after.txt").path }
        #expect(!after.isEmpty)
    }

    @Test func rootThatGoesIsARescanAndIsFollowedOnceItIsBack() async throws {
        let root = folder.appending(path: "a")
        let changes = watcher.changes(under: root, latency: .milliseconds(20))
        try FileManager.default.removeItem(at: root)
        let gone = await events(in: changes) { $0.path == root.path && $0.flags.contains(.mustRescan) }
        #expect(!gone.isEmpty)
        try write("a/back.txt")
        let back = await events(in: changes) {
            $0.path == root.appending(path: "back.txt").path || $0.flags.contains(.mustRescan)
        }
        #expect(!back.isEmpty)
    }

    @Test func streamsOverOneTreeShareItsWatchesAndOneEndingLeavesTheOther() async throws {
        let inner = folder.appending(path: "a")
        let outer = watcher.changes(under: folder, latency: .milliseconds(20))
        let ending = Task {
            for await _ in watcher.changes(under: inner, latency: .milliseconds(20)) {}
        }
        #expect(await eventually { watcher.streamCount == 2 })
        ending.cancel()
        #expect(await eventually { watcher.streamCount == 1 })
        await ending.value
        try write("a/b/still.txt")
        let seen = await events(in: outer) { $0.path == path("a/b/still.txt") }
        #expect(!seen.isEmpty)
    }

    @Test func fileWhoseNameIsNotUTF8IsARescanOfItsFolder() async throws {
        let changes = watcher.changes(under: folder, latency: .milliseconds(20))
        // Linux takes any bytes but `/` and NUL in a name; no path a stream tells can carry these.
        let name: [UInt8] = Array(path("a").utf8) + [UInt8(ascii: "/"), 0xFF, 0xFE, 0]
        let descriptor = name.withUnsafeBufferPointer { bytes in
            bytes.withMemoryRebound(to: CChar.self) { name in
                name.baseAddress.map { open($0, O_CREAT | O_WRONLY | O_CLOEXEC, 0o644) } ?? -1
            }
        }
        try #require(descriptor >= 0)
        close(descriptor)
        let seen = await events(in: changes) { $0.path == path("a") && $0.flags.contains(.mustRescan) }
        #expect(seen.allSatisfy { $0.path.hasPrefix(folder.path) && !$0.path.contains("\u{FFFD}") })
    }

    @Test func instanceIsLetGoOnceNothingIsWatched() async throws {
        let task = Task {
            for await _ in watcher.changes(under: folder, latency: .milliseconds(20)) {}
        }
        #expect(watcher.canWatch)
        #expect(watcher.hasInstance)
        task.cancel()
        await task.value
        #expect(await eventually { !watcher.hasInstance })
    }

    @Test func overflowedQueueIsARescanOfEveryRoot() throws {
        let descriptor = inotify_init1(Int32(IN_CLOEXEC))
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var watches = Watches()
        watches.descriptor = descriptor
        let (_, signal) = AsyncStream.makeStream(of: Void.self)
        let (id, walks) = watches.subscribe(root: folder.path, signal: signal, log: NoLog())
        #expect(walks == [Watches.Walk(stream: id, folder: folder.path, telling: false)])
        let again = watches.handle([InotifyEvent(watch: -1, mask: UInt32(IN_Q_OVERFLOW), name: "")])
        #expect(watches.take(id) == [FileEvent(path: folder.path, flags: .mustRescan)])
        // The tree is read again for the folders made meanwhile.
        #expect(again == walks)
    }

    // Root reads a folder of mode 0 all the same: there is nothing it cannot watch.
    @Test(.enabled(if: getuid() != 0))
    func streamThatCanWatchNothingTellsARescanAndEnds() async throws {
        // A root whose closest folder above cannot be watched: inotify refuses a folder the user cannot read.
        let locked = folder.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        var seen: [FileEvent] = []
        for await batch in watcher.changes(under: locked.appending(path: "inner/root"), latency: .milliseconds(20)) {
            seen += batch
        }
        #expect(seen == [FileEvent(path: locked.appending(path: "inner/root").path, flags: .mustRescan)])
    }

    @Test func eventsAreReadFromWhatTheKernelWrites() {
        var bytes: [UInt8] = []
        func append(watch: Int32, mask: UInt32, name: String) {
            let padded = name.isEmpty ? [] : Array(name.utf8) + [UInt8](repeating: 0, count: 16 - name.utf8.count)
            var event = inotify_event()
            event.wd = watch
            event.mask = mask
            event.len = UInt32(padded.count)
            withUnsafeBytes(of: &event) { bytes += $0 }
            bytes += padded
        }
        append(watch: 1, mask: UInt32(IN_CREATE), name: "a.txt")
        append(watch: 2, mask: UInt32(IN_DELETE_SELF), name: "")
        var invalid = inotify_event()
        invalid.wd = 3
        invalid.mask = UInt32(IN_CREATE)
        invalid.len = 16
        withUnsafeBytes(of: &invalid) { bytes += $0 }
        bytes += [0xFF, 0xFE] + [UInt8](repeating: 0, count: 14)
        #expect(
            InotifyEvent.parse(bytes) == [
                InotifyEvent(watch: 1, mask: UInt32(IN_CREATE), name: "a.txt"),
                InotifyEvent(watch: 2, mask: UInt32(IN_DELETE_SELF), name: ""),
                InotifyEvent(watch: 3, mask: UInt32(IN_CREATE), name: nil),
            ]
        )
    }
}

struct NoLog: HostLog {
    func error(_ message: String) {}
}
