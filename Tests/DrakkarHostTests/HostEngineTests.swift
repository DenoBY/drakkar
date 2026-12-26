import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The engine in this process: what is its own rather than every host's.
@Suite(.hangGuard)
struct HostEngineTests {
    @Test func engineForgetsAConnectionTheClientClosed() async throws {
        let host = InProcessHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        #expect(await host.engine.connectionCount == 1)
        await client.disconnect()
        #expect(await eventually { await host.engine.connectionCount == 0 })
    }

    @Test func missedEventsLongerThanAnRPCFrameComeAsTheTopicsSnapshot() async throws {
        let host = InProcessHost()
        func client() -> HostClient {
            HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
        }
        let first = client()
        try await first.connect(over: await host.connect())
        var deliveries = await first.events([.reviewNotes]).makeAsyncIterator()
        let start = try #require(try await deliveries.next())
        let note = JSONValue.string(String(repeating: "n", count: 16 * 1024))
        for index in 0..<32 {
            await host.engine.publish(.unknown(.reviewNotes, kind: "changed", payload: note), key: "\(index)")
        }
        let second = client()
        try await second.connect(over: await host.connect())
        var resumed = await second.events([.reviewNotes], after: start.position).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await resumed.next() else {
            Issue.record("No snapshot in place of the missed events")
            return
        }
        #expect(snapshots.map(\.topic) == [.reviewNotes])
    }

    @Test func hostInsideTheAppNeitherHandsOverNorStops() async throws {
        let host = InProcessHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        await #expect(throws: HostError.refused(.notADaemon)) {
            try await client.call(.handover, HandoverParams(build: "newer"))
        }
        await #expect(throws: HostError.refused(.notADaemon)) { try await client.call(.shutdown, HostShutdownParams()) }
        #expect(await host.engine.connectionCount == 1)
        await client.disconnect()
    }

    @Test func machineThatCannotWatchRefusesTheWatchAndTheLiveSessionsRatherThanTellingNothing() async throws {
        let host = InProcessHost(platform: UnwatchingPlatform())
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        let folder = URL(filePath: "/tmp", directoryHint: .isDirectory)
        let watch = FilesCall.watch(
            root: folder,
            latencyMilliseconds: 50,
            id: UUID(),
            project: folder.path(percentEncoded: false)
        )
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            _ = try await client.open(RPCMethod<FilesCall, StreamedAnswer>(watch.method, changesState: false), watch)
        }
        let live: [SessionsCall] = [
            .watch(scope: SessionScope(directories: [folder]), id: UUID()),
            .follow(file: folder.appending(path: "s.jsonl"), agent: .claude, id: UUID()),
            .watchLive(id: UUID()),
        ]
        for call in live {
            await #expect(throws: HostError.refused(.notOnThisMachine)) {
                _ = try await client.open(
                    RPCMethod<SessionsCall, StreamedAnswer>(call.method, changesState: false),
                    call
                )
            }
        }
        // What reads the disk once still answers.
        let listed = SessionsCall.list(scope: SessionScope(directories: [folder]))
        _ = try await client.open(RPCMethod<SessionsCall, StreamedAnswer>(listed.method, changesState: false), listed)
        await client.disconnect()
    }

    @Test func watchTheHostEndedBeforeTellingAnythingOpensAgain() async throws {
        let platform = RacingWatchPlatform()
        let host = InProcessHost(platform: platform)
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-race-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var events = HostFolderWatcher(client: client).serving(project: folder)
            .changes(under: folder, latency: .milliseconds(20))
            .makeAsyncIterator()
        // Once for the stream the host ended at once, once for the one opened again.
        for _ in 0..<2 { #expect(await events.next()?.first?.flags == .mustRescan) }
        #expect(platform.opened.withLock { $0 } == 2)
        try Data("x".utf8).write(to: folder.appending(path: "new.txt"))
        var seen = false
        while !seen, let batch = await events.next() {
            seen = batch.contains { $0.path.hasSuffix("/new.txt") }
        }
        #expect(seen)
        await client.disconnect()
    }

    @Test func clientThatAnswersIsDisconnectedAndLogged() async throws {
        let platform = RecordingPlatform()
        let host = InProcessHost(platform: platform)
        let connection = FrameConnection(transport: await host.connect(), role: .client)
        await connection.start()
        try connection.sendRPC(Array(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8))
        #expect(await connection.ended() == .transportClosed)
        #expect(await eventually { await host.engine.connectionCount == 0 })
        #expect(platform.errors.count == 1)
    }
}

@Suite("Watches of a host")
struct WatchesTests {
    @Test("An unwatch that comes before the watch's stream starts stops it; a stopped watch's end leaves a new one")
    func unwatchBeforeTheStream() async {
        let watches = Watches()
        let id = UUID()
        await watches.expect(id)
        await watches.stop(id)
        let work = Task<Void, Never> {}
        #expect(await watches.add(id, work) == false)

        let second = UUID()
        await watches.expect(second)
        let first = Task<Void, Never> { try? await Task.sleep(for: .seconds(3600)) }
        #expect(await watches.add(second, first))
        let next = Task<Void, Never> { try? await Task.sleep(for: .seconds(3600)) }
        await watches.stop(second)
        await watches.expect(second)
        #expect(await watches.add(second, next))
        await watches.remove(second, first)
        await watches.stop(second)
        #expect(next.isCancelled)
        #expect(first.isCancelled)
    }
}

/// A machine whose watcher cannot watch now, as Linux past the user's limit of inotify instances.
private struct UnwatchingPlatform: HostPlatform {
    let system = HostSystem(os: "linux", arch: "aarch64")
    let log: DrakkarLog = .silent
    let processes: any ProcessRunner = TestProcesses()
    let watcher: (any FolderWatcher)? = NoFolderWatcher()

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}

/// A machine whose first watch ends before it tells anything, as one whose last inotify instance another took between
/// the check and the start; the next ones follow the folder.
private final class RacingWatchPlatform: HostPlatform, FolderWatcher, Sendable {
    let system = HostSystem(os: "linux", arch: "aarch64")
    let log: DrakkarLog = .silent
    let processes: any ProcessRunner = TestProcesses()
    let opened = Mutex(0)
    var watcher: (any FolderWatcher)? { self }

    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        let first = opened.withLock { count in
            count += 1
            return count == 1
        }
        guard !first else { return AsyncStream { $0.finish() } }
        return PollingWatcher(interval: .milliseconds(20)).changes(under: root, latency: latency)
    }

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}
