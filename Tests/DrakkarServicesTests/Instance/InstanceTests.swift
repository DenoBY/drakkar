import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// A data folder with a short path: a Unix socket path holds at most 103 bytes.
private final class ShortFolder: Sendable {
    let folder: AppSupportFolder

    init() throws {
        let suffix = UUID().uuidString.prefix(8)
        let url = FileManager.default.temporaryDirectory.appending(path: "di-\(suffix)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folder = AppSupportFolder(url: url)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder.url)
    }
}

@Suite("One Drakkar per data folder", .hangGuard)
struct InstanceTests {
    @Test("The first claim holds the folder and writes its pid; a second one finds it taken by that pid")
    func claimTwice() throws {
        let temp = try ShortFolder()
        guard case .owner(let lock) = try InstanceLock.claim(temp.folder) else {
            Issue.record("expected to hold the folder")
            return
        }
        #expect(lock.closesOnExec)
        guard case .taken(let pid) = try InstanceLock.claim(temp.folder) else {
            Issue.record("expected the folder to be taken")
            return
        }
        #expect(pid == getpid())
        withExtendedLifetime(lock) {}
    }

    @Test("A data folder made by the first claim is its owner's alone, and one that was there keeps its mode")
    func folderMode() throws {
        let temp = try ShortFolder()
        let folder = AppSupportFolder(url: temp.folder.url.appending(path: "new", directoryHint: .isDirectory))
        let mode = {
            try FileManager.default.attributesOfItem(atPath: folder.url.path(percentEncoded: false))[.posixPermissions]
                as? Int
        }
        _ = try InstanceLock.claim(folder)
        #expect(try mode() == 0o700)
        #expect(chmod(folder.url.path(percentEncoded: false), 0o755) == 0)
        _ = try InstanceLock.claim(folder)
        #expect(try mode() == 0o755)
    }

    @Test("A released lock and a lock file left by a crashed Drakkar do not keep the folder")
    func staleLock() throws {
        let temp = try ShortFolder()
        try Data("99999\n".utf8).write(to: temp.folder.file(InstanceLock.fileName))
        // The scope releases the first claim before the second.
        do {
            let first = try InstanceLock.claim(temp.folder)
            guard case .owner = first else {
                Issue.record("a lock file without a holder kept the folder")
                return
            }
        }
        guard case .owner = try InstanceLock.claim(temp.folder) else {
            Issue.record("a released lock kept the folder")
            return
        }
    }

    @Test("A released lock frees the folder at once while this process starts others")
    func releasedWhileStarting() async throws {
        let temp = try ShortFolder()
        let runner = SystemProcessRunner()
        // A process being started shares this process's descriptors until its exec drops them.
        let starting = (0..<4).map { _ in
            Task {
                while !Task.isCancelled { _ = try? await runner.run(ProcessRequest(executable: "/usr/bin/true")) }
            }
        }
        var kept = 0
        do {
            for _ in 0..<500 {
                guard case .owner = try InstanceLock.claim(temp.folder) else {
                    kept += 1
                    continue
                }
            }
        } catch {
            Issue.record(error)
        }
        // Stopped before the test ends, so no launch of theirs reaches the tests that follow.
        for task in starting {
            task.cancel()
            await task.value
        }
        #expect(kept == 0, "a released lock kept the folder")
    }

    @Test("The claim creates a missing data folder")
    func createsFolder() throws {
        let temp = try ShortFolder()
        let nested = AppSupportFolder(url: temp.folder.url.appending(path: "Drakkar", directoryHint: .isDirectory))
        guard case .owner = try InstanceLock.claim(nested) else {
            Issue.record("expected to hold the new folder")
            return
        }
    }

    @Test("A request sent to the folder reaches its holder, over a socket a crashed holder left behind")
    func sendAndReceive() async throws {
        let temp = try ShortFolder()
        try Data("left behind".utf8).write(to: temp.folder.file(InstanceChannel.fileName))
        guard case .owner(let lock) = try InstanceLock.claim(temp.folder) else {
            Issue.record("expected to hold the folder")
            return
        }
        let channel = try InstanceChannel.listen(in: temp.folder, holding: lock)
        var requests = channel.requests.makeAsyncIterator()
        let request = LaunchRequest(folders: ["/Users/dev/Projects/sundial", "/Users/dev/Projects/caf\u{E9}"])
        try await InstanceChannel.send(request, to: temp.folder, waitingUpTo: .seconds(5))
        #expect(await requests.next() == request)
        try await InstanceChannel.send(LaunchRequest(folders: []), to: temp.folder, waitingUpTo: .seconds(5))
        #expect(await requests.next() == LaunchRequest(folders: []))
        channel.stop()
        #expect(await requests.next() == nil)
    }

    @Test("A launch waits for a holder that is still starting to listen")
    func waitsForListener() async throws {
        let temp = try ShortFolder()
        guard case .owner(let lock) = try InstanceLock.claim(temp.folder) else {
            Issue.record("expected to hold the folder")
            return
        }
        let folder = temp.folder
        let request = LaunchRequest(folders: ["/Users/dev/Projects/sundial"])
        let (retries, retried) = AsyncStream.makeStream(of: Void.self)
        let sending = Task {
            try await InstanceChannel.send(request, to: folder, waitingUpTo: .seconds(20)) { retried.yield() }
        }
        var attempts = retries.makeAsyncIterator()
        #expect(await attempts.next() != nil)
        let channel = try InstanceChannel.listen(in: temp.folder, holding: lock)
        var requests = channel.requests.makeAsyncIterator()
        try await sending.value
        #expect(await requests.next() == request)
    }

    @Test("Garbage on the socket is dropped and the next request still arrives")
    func garbage() async throws {
        let temp = try ShortFolder()
        guard case .owner(let lock) = try InstanceLock.claim(temp.folder) else {
            Issue.record("expected to hold the folder")
            return
        }
        let channel = try InstanceChannel.listen(in: temp.folder, holding: lock)
        var requests = channel.requests.makeAsyncIterator()
        try InstanceChannelProbe.write(Data("not json".utf8), to: temp.folder)
        let request = LaunchRequest(folders: ["/tmp/a"])
        try await InstanceChannel.send(request, to: temp.folder, waitingUpTo: .seconds(5))
        #expect(await requests.next() == request)
    }

    @Test("Nobody listening: sending gives up after the wait")
    func nobodyListening() async throws {
        let temp = try ShortFolder()
        await #expect(throws: InstanceError.self) {
            try await InstanceChannel.send(
                LaunchRequest(folders: []),
                to: temp.folder,
                waitingUpTo: .milliseconds(200)
            )
        }
    }

    @Test("A data folder too deep for a socket path is refused")
    func pathTooLong() throws {
        let temp = try ShortFolder()
        let deep = AppSupportFolder(url: temp.folder.url.appending(path: String(repeating: "d", count: 120)))
        guard case .owner(let lock) = try InstanceLock.claim(deep) else {
            Issue.record("expected to hold the folder")
            return
        }
        #expect(throws: InstanceError.self) { try InstanceChannel.listen(in: deep, holding: lock) }
    }
}

/// Raw bytes on the channel's socket, as a stray program could send them.
private enum InstanceChannelProbe {
    static func write(_ body: Data, to folder: AppSupportFolder) throws {
        let path = folder.file(InstanceChannel.fileName).path(percentEncoded: false)
        let handle = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(handle >= 0)
        defer { close(handle) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(handle, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0)
        let written = body.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
        try #require(written == body.count)
    }
}
