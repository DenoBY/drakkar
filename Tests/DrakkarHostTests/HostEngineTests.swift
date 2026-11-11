import DrakkarModel
import DrakkarProtocol
import Foundation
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
        for index in 0..<32 { await host.engine.publish(.reviewNotes, key: "\(index)", kind: "changed", payload: note) }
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
        await #expect(throws: HostError.refused(.notADaemon)) { try await client.call(.shutdown, Empty()) }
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
        let watch = FilesCall.watch(root: folder, latencyMilliseconds: 50, id: UUID())
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            _ = try await client.open(RPCMethod<FilesCall, StreamedAnswer>(watch.method, changesState: false), watch)
        }
        let live: [SessionsCall] = [
            .watch(scope: SessionScope(directories: [folder]), id: UUID()),
            .follow(file: folder.appending(path: "s.jsonl"), id: UUID()),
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
    let log: any HostLog = SilentLog()
    let processes: any ProcessRunner = TestProcesses()
    let watcher: (any FolderWatcher)? = NoFolderWatcher()

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}
