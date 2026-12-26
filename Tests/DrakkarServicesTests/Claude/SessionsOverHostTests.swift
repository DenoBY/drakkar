import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

private typealias Lines = TranscriptLines

/// The engine's platform for these tests: folders and growing files through the test's own watcher.
private struct WatchedPlatform: HostPlatform {
    let watcher: (any FolderWatcher)?
    let follower: any FileFollower
    var system: HostSystem { HostSystem(os: "macos", arch: "aarch64") }
    var log: DrakkarLog { DrakkarLog.silent }
    var processes: any ProcessRunner { SystemProcessRunner() }

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}

/// Sessions through `sessions.*` on this Mac's host: the same as the store on the disk gives from the same files.
@Suite("Sessions over the host", .hangGuard)
struct SessionsOverHostTests {
    /// A `~/.claude` with sessions of a project and its workspace, read directly and through a host.
    private struct Fixture {
        let temp: TempFolder
        let home: ClaudeFolders
        let root: URL
        let workspaces: URL
        let hostWatcher = FakeFileWatcher()
        let directWatcher = FakeFileWatcher()
        let direct: ClaudeSessions
        let engine: HostEngine
        let client: HostClient
        let store: HostSessionStore

        init() async throws {
            temp = try TempFolder()
            home = ClaudeFolders(root: try temp.folder("claude"))
            root = try temp.folder("work/sundial")
            workspaces = try temp.folder("work/sundial/.worktrees")
            let platform = WatchedPlatform(watcher: hostWatcher, follower: hostWatcher)
            engine = HostEngine.userMacForTests(
                identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
                platform: platform,
                storage: .inMemory,
                adapters: HostAgentAdapters([ClaudeHostAdapter(folders: home)], registry: AgentRegistry([]))
            )
            direct = ClaudeSessions(home: home, watcher: directWatcher, follower: directWatcher)
            client = HostClient(
                identity: HostClient.Identity(
                    build: "test",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                )
            )
            try await client.connect(over: await engine.connectInMemory())
            store = HostSessionStore(client: client)
        }

        var scope: SessionScope { SessionScope(directories: [root], workspacesFolders: [workspaces]) }

        func path(_ url: URL) -> String { PathKey.plain(url) }

        @discardableResult
        func transcript(_ id: String, in folder: URL, lines: [String]) throws -> URL {
            let name = ProjectFolderName.encode(path(folder))
            return try temp.write(lines.joined(separator: "\n") + "\n", to: "claude/projects/\(name)/\(id).jsonl")
        }
    }

    @Test("The list, a transcript, the running sessions and a lookup are what the store on the disk gives")
    func readsAsTheDisk() async throws {
        let fixture = try await Fixture()
        let rootPath = fixture.path(fixture.root)
        let workspace = try fixture.temp.folder("work/sundial/.worktrees/ws-1")
        let file = try fixture.transcript(
            "11111111-1111-1111-1111-111111111111",
            in: fixture.root,
            lines: [
                Lines.user("u1", "Make the sundial tell the hour", cwd: rootPath),
                Lines.assistant("a1", parent: "u1", "**Done**: it tells the hour.", cwd: rootPath),
            ]
        )
        try fixture.transcript(
            "22222222-2222-2222-2222-222222222222",
            in: workspace,
            lines: [Lines.user("u1", "Fix the shadow", cwd: fixture.path(workspace), at: "2026-10-13T09:00:00.000Z")]
        )
        let running = #"{"pid":\#(getpid()),"sessionId":"11111111-1111-1111-1111-111111111111","status":"busy"}"#
        try fixture.temp.write(running, to: "claude/sessions/\(getpid()).json")
        // A workspace deleted since: its sessions are still the project's.
        try FileManager.default.removeItem(at: workspace)

        let listed = await fixture.store.sessions(in: fixture.scope)
        #expect(listed.count == 2)
        #expect(listed == (await fixture.direct.sessions(in: fixture.scope)))
        #expect(
            try await fixture.store.transcript(at: file, of: .claude)
                == (try await fixture.direct.transcript(at: file, of: .claude))
        )
        #expect(await fixture.store.liveSessions() == (await fixture.direct.liveSessions()))
        #expect(await fixture.store.liveSessions().first?.status == .busy)
        #expect(await fixture.store.hasTranscript(ofSession: "11111111-1111-1111-1111-111111111111") == true)
        #expect(await fixture.store.hasTranscript(ofSession: "33333333-3333-3333-3333-333333333333") == false)
        let titled = await fixture.store.title(
            of: AgentSession(agent: .claude, id: "11111111-1111-1111-1111-111111111111"),
            in: fixture.root
        )
        #expect(titled == SessionTitle(text: "Make the sundial tell the hour", source: .firstPrompt))
        #expect(
            await fixture.store.title(
                of: AgentSession(agent: .claude, id: "33333333-3333-3333-3333-333333333333"),
                in: fixture.root
            ) == nil
        )
        await #expect(throws: SessionStoreError.self) {
            try await fixture.store.transcript(at: fixture.root.appending(path: "missing.jsonl"), of: .claude)
        }
    }

    @Test("Without a connection whether a session has a transcript is not known, not false")
    func lookupWithoutConnection() async throws {
        let fixture = try await Fixture()
        await fixture.client.disconnect()
        #expect(await fixture.store.hasTranscript(ofSession: "11111111-1111-1111-1111-111111111111") == nil)
    }

    @Test("A rename through the host lands in the transcript as the agent's own rename does")
    func renames() async throws {
        let fixture = try await Fixture()
        let rootPath = fixture.path(fixture.root)
        try fixture.transcript(
            "11111111-1111-1111-1111-111111111111",
            in: fixture.root,
            lines: [Lines.user("u1", "Hello", cwd: rootPath)]
        )
        let session = try #require(await fixture.store.sessions(in: fixture.scope).first)
        try await fixture.store.rename(session, to: "Sundial hours")
        #expect(await fixture.direct.sessions(in: fixture.scope).first?.title == "Sundial hours")
        await #expect(throws: SessionStoreError.emptyTitle) { try await fixture.store.rename(session, to: "  ") }
    }

    @Test("Following through the host gives the transcript, then each append; a missing one fails")
    func follows() async throws {
        let fixture = try await Fixture()
        let rootPath = fixture.path(fixture.root)
        let first = Lines.user("u1", "Hello", cwd: rootPath) + "\n"
        let file = try fixture.temp.write(first, to: "claude/projects/x/s.jsonl")
        var updates = fixture.store.followTranscript(at: file, of: .claude).makeAsyncIterator()
        #expect(try await updates.next() == (try await fixture.direct.transcript(at: file, of: .claude)))

        #expect(await eventually { fixture.hostWatcher.follows.count == 1 })
        let reply = Lines.assistant("a1", parent: "u1", "Hi", cwd: rootPath) + "\n"
        fixture.hostWatcher.send(.appended(Data(reply.utf8), offset: UInt64(first.utf8.count)))
        let grown = try #require(try await updates.next())
        #expect(grown.count == 2)
        #expect(grown.last == .answer(markdown: "Hi"))
        fixture.hostWatcher.send(.truncated)
        #expect(try await updates.next()?.isEmpty == true)

        var missing = fixture.store.followTranscript(at: fixture.root.appending(path: "missing.jsonl"), of: .claude)
            .makeAsyncIterator()
        await #expect(throws: SessionStoreError.self) { _ = try await missing.next() }
    }

    @Test("A long transcript followed through the host comes whole, though the host sends it in parts")
    func followsALongTranscript() async throws {
        let fixture = try await Fixture()
        let rootPath = fixture.path(fixture.root)
        let text = String(repeating: "x", count: 4096)
        var lines = [Lines.user("u", "Hello", cwd: rootPath)]
        lines += (0..<800).map {
            Lines.assistant("a\($0)", parent: $0 == 0 ? "u" : "a\($0 - 1)", "\($0) \(text)", cwd: rootPath)
        }
        let file = try fixture.temp.write(lines.joined(separator: "\n") + "\n", to: "claude/projects/x/long.jsonl")
        let direct = try await fixture.direct.transcript(at: file, of: .claude)
        #expect(TranscriptLine.lines(from: [], to: direct).count > 1)
        var updates = fixture.store.followTranscript(at: file, of: .claude).makeAsyncIterator()
        #expect(try await updates.next() == direct)
    }

    @Test("A followed transcript and the running sessions come whole again once the connection is back")
    func liveStreamsOpenAgainAfterADrop() async throws {
        let fixture = try await Fixture()
        let rootPath = fixture.path(fixture.root)
        let first = Lines.user("u1", "Hello", cwd: rootPath) + "\n"
        let file = try fixture.temp.write(first, to: "claude/projects/x/s.jsonl")
        var updates = fixture.store.followTranscript(at: file, of: .claude).makeAsyncIterator()
        var live = fixture.store.liveSessionUpdates().makeAsyncIterator()
        let whole = try await fixture.direct.transcript(at: file, of: .claude)
        #expect(try await updates.next() == whole)
        #expect(await live.next() == (await fixture.direct.liveSessions()))

        await fixture.client.disconnect()
        try await fixture.client.connect(over: await fixture.engine.connectInMemory())
        #expect(try await updates.next() == whole)
        #expect(await live.next() == (await fixture.direct.liveSessions()))
    }

    @Test("A consumer that lets a live stream go stops what the host follows for it, the connection still up")
    func consumerLeavingStops() async throws {
        let fixture = try await Fixture()
        let rootPath = fixture.path(fixture.root)
        let file = try fixture.transcript("s", in: fixture.root, lines: [Lines.user("u1", "Hello", cwd: rootPath)])
        do {
            var transcript = fixture.store.followTranscript(at: file, of: .claude).makeAsyncIterator()
            var updates = fixture.store.sessionUpdates(in: fixture.scope).makeAsyncIterator()
            _ = try await transcript.next()
            _ = await updates.next()
            #expect(await eventually { fixture.hostWatcher.follows.count == 1 })
        }
        // Letting a stream go is only the client's: the host stops for `sessions.stop`.
        #expect(await eventually { fixture.hostWatcher.endedFollowCount == 1 })
        #expect(
            await eventually {
                fixture.hostWatcher.changeStreamCount > 0
                    && fixture.hostWatcher.endedChangeStreamCount == fixture.hostWatcher.changeStreamCount
            }
        )
        guard case .connected = await fixture.client.state else {
            Issue.record("The connection ended")
            return
        }
    }

    @Test("The updates of a scope come now and after a change of its transcripts, as on the disk")
    func updates() async throws {
        let fixture = try await Fixture()
        let rootPath = fixture.path(fixture.root)
        var updates = fixture.store.sessionUpdates(in: fixture.scope).makeAsyncIterator()
        #expect(await updates.next()?.isEmpty == true)
        let file = try fixture.transcript("s", in: fixture.root, lines: [Lines.user("u1", "Hello", cwd: rootPath)])
        #expect(await eventually { fixture.hostWatcher.changeStreamCount > 0 })
        fixture.hostWatcher.send([FileEvent(path: file.path(percentEncoded: false), flags: .modified)])
        #expect(await updates.next() == (await fixture.direct.sessions(in: fixture.scope)))
    }
}
