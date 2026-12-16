import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarModel
@testable import DrakkarServices

private typealias Lines = TranscriptLines

/// A fake `~/.claude` with a project, its worktree and an unrelated project.
private struct Fixture {
    let temp: TempFolder
    let home: ClaudeHome
    let root: URL
    let worktree: URL
    let watcher = FakeFileWatcher()

    init() throws {
        temp = try TempFolder()
        home = ClaudeHome(root: try temp.folder("claude"))
        root = try temp.folder("work/sundial")
        worktree = try temp.folder("work/sundial/.worktrees/ws-1")
    }

    var rootPath: String { FilePaths.plainPath(of: root) }
    var worktreePath: String { FilePaths.plainPath(of: worktree) }

    func folderName(_ path: String) -> String {
        ProjectFolderName.encode(path)
    }

    @discardableResult
    func transcript(_ id: String, in path: String, lines: [String]) throws -> URL {
        try temp.write(lines.joined(separator: "\n") + "\n", to: "claude/projects/\(folderName(path))/\(id).jsonl")
    }

    func store(alive: Set<Int32> = []) -> ClaudeSessions {
        ClaudeSessions(home: ClaudeFolders(root: home.root), watcher: watcher, follower: watcher) {
            alive.contains($0.pid)
        }
    }
}

/// Records the transcripts a store reads for its index and holds the first `held` reads until released.
private actor ReadGate {
    private(set) var reads: [String] = []
    /// Whether each held read found its task cancelled when released.
    private(set) var cancelledHeld: [Bool] = []
    private let held: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var released = false

    init(holding held: Int) {
        self.held = held
    }

    func read(_ file: URL) async {
        reads.append(file.lastPathComponent)
        guard !released, reads.count <= held else { return }
        await withCheckedContinuation { waiting.append($0) }
        cancelledHeld.append(Task.isCancelled)
    }

    func release() {
        released = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@Suite("Claude session store", .hangGuard)
struct SessionStoreTests {
    @Test("ClaudeHome honours CLAUDE_CONFIG_DIR and falls back to ~/.claude")
    func claudeHome() {
        let home = URL(filePath: "/Users/dev", directoryHint: .isDirectory)
        #expect(ClaudeHome(environment: [:], home: home).root.path(percentEncoded: false) == "/Users/dev/.claude/")
        let custom = ClaudeHome(environment: ["CLAUDE_CONFIG_DIR": "/Volumes/x/claude"], home: home)
        #expect(custom.projects.path(percentEncoded: false) == "/Volumes/x/claude/projects/")
        #expect(
            ClaudeHome(environment: ["CLAUDE_CONFIG_DIR": "relative"], home: home).root
                == home.appending(path: ".claude", directoryHint: .isDirectory)
        )
        // As the hosts' ClaudeFolders reads it: `~/` is the home.
        let tilde = ClaudeHome(environment: ["CLAUDE_CONFIG_DIR": "~/agents"], home: home)
        #expect(tilde.root.path(percentEncoded: false) == "/Users/dev/agents/")
        let file = ClaudeHome.userSettingsFile(environment: ["CLAUDE_CONFIG_DIR": "~/agents"], home: home)
        #expect(file.path(percentEncoded: false) == "/Users/dev/agents/.claude.json")
    }

    @Test("Project folders cover the real path and the path as given")
    func projectFolders() throws {
        let home = ClaudeHome(root: URL(filePath: "/c", directoryHint: .isDirectory))
        let folders = home.projectFolders(for: URL(filePath: "/tmp/", directoryHint: .isDirectory))
        #expect(folders.map(\.lastPathComponent) == ["-private-tmp", "-tmp"])
        let plain = home.projectFolders(for: URL(filePath: "/nonexistent/a_b", directoryHint: .isDirectory))
        #expect(plain.map(\.lastPathComponent) == ["-nonexistent-a-b"])
    }

    @Test("Sessions of the root and its worktrees are listed newest first; others are not")
    func index() async throws {
        let fixture = try Fixture()
        try fixture.transcript(
            "old",
            in: fixture.rootPath,
            lines: [Lines.user("u1", "First task", cwd: fixture.rootPath, at: "2026-10-01T10:00:00.000Z")]
        )
        try fixture.transcript(
            "new",
            in: fixture.worktreePath,
            lines: [
                Lines.user("u1", "Worktree task", cwd: fixture.worktreePath, at: "2026-10-05T10:00:00.000Z"),
                Lines.assistant("a1", parent: "u1", "Done", cwd: fixture.worktreePath),
            ]
        )
        try fixture.transcript("other", in: "/elsewhere", lines: [Lines.user("u1", "Not ours", cwd: "/elsewhere")])
        try fixture.transcript("nocwd", in: fixture.rootPath, lines: [#"{"type":"ai-title","aiTitle":"x"}"#])
        try fixture.temp.write(
            Lines.user("u1", "Subagent", cwd: fixture.rootPath) + "\n",
            to: "claude/projects/\(fixture.folderName(fixture.rootPath))/old/subagents/agent-1.jsonl"
        )

        let sessions = await fixture.store().sessions(in: [fixture.root, fixture.worktree])
        #expect(sessions.map(\.id) == ["new", "old"])
        #expect(sessions.map(\.title) == ["Worktree task", "First task"])
        #expect(sessions.map(\.messageCount) == [2, 1])
        #expect(sessions[0].cwd.path(percentEncoded: false).hasPrefix(fixture.worktreePath))
    }

    @Test("Sessions of removed workspaces are listed; lookalike folders and other projects are not")
    func removedWorkspaces() async throws {
        let fixture = try Fixture()
        let removedPath = fixture.rootPath + "/.worktrees/ws-9"
        try fixture.transcript("gone", in: removedPath, lines: [Lines.user("u1", "Old work", cwd: removedPath)])
        try fixture.transcript(
            "live",
            in: fixture.worktreePath,
            lines: [Lines.user("u1", "Current", cwd: fixture.worktreePath, at: "2026-10-01T10:00:00.000Z")]
        )
        let siblingPath = fixture.rootPath + "-old/.worktrees/ws-1"
        try fixture.transcript("sibling", in: siblingPath, lines: [Lines.user("u1", "Not ours", cwd: siblingPath)])
        // Their folder names start with the same prefix, but they did not run in .worktrees.
        for (id, path) in [("old", "/.worktrees-old/x"), ("underscore", "/_worktrees/y")] {
            let cwd = fixture.rootPath + path
            try fixture.transcript(id, in: cwd, lines: [Lines.user("u1", "Lookalike", cwd: cwd)])
        }
        let workspaces = fixture.root.appending(path: ".worktrees", directoryHint: .isDirectory)
        #expect(
            fixture.home.projectFolderPrefixes(inside: workspaces) == [
                fixture.folderName(fixture.rootPath) + "--worktrees-"
            ]
        )

        let store = fixture.store()
        let scope = SessionScope(directories: [fixture.root, fixture.worktree], workspacesFolders: [workspaces])
        #expect(Set(await store.sessions(in: scope).map(\.id)) == ["gone", "live"])
        #expect(await store.sessions(in: [fixture.root, fixture.worktree]).map(\.id) == ["live"])
    }

    @Test("A home behind a symlink lists a workspace's session once, found both directly and by prefix")
    func homeBehindSymlink() async throws {
        let fixture = try Fixture()
        try fixture.transcript(
            "live",
            in: fixture.worktreePath,
            lines: [
                Lines.user("u1", "Work", cwd: fixture.worktreePath)
            ]
        )
        let real = fixture.home.projects.deletingLastPathComponent()
        let link = real.deletingLastPathComponent().appending(path: "claude-link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = ClaudeSessions(home: ClaudeFolders(root: link), watcher: fixture.watcher, follower: fixture.watcher)
        { _ in false }
        let workspaces = fixture.root.appending(path: ".worktrees", directoryHint: .isDirectory)
        let scope = SessionScope(directories: [fixture.worktree], workspacesFolders: [workspaces])
        #expect(await store.sessions(in: scope).map(\.id) == ["live"])
    }

    @Test("Several copy folders are searched: the legacy one and Claude's copies in the main checkout")
    func severalFolders() async throws {
        let fixture = try Fixture()
        for (id, path) in [("legacy", "/.worktrees/ws-9"), ("agent", "/.claude/worktrees/agent-a")] {
            let cwd = fixture.rootPath + path
            try fixture.transcript(id, in: cwd, lines: [Lines.user("u1", "Work", cwd: cwd)])
        }
        let folders = [".worktrees", ".claude/worktrees"].map {
            fixture.root.appending(path: $0, directoryHint: .isDirectory)
        }
        let scope = SessionScope(directories: [fixture.root], workspacesFolders: folders)
        let found = await fixture.store().sessions(in: scope)
        #expect(Set(found.map(\.id)) == ["legacy", "agent"])
    }

    @Test("Prefixes of a workspaces folder that is gone still use the real path of its parent")
    func prefixesOfMissingFolder() throws {
        let fixture = try Fixture()
        let missing = fixture.root.appending(path: "gone-folder", directoryHint: .isDirectory)
        #expect(
            fixture.home.projectFolderPrefixes(inside: missing) == [
                fixture.folderName(fixture.rootPath) + "-gone-folder-"
            ]
        )
    }

    @Test("A grown transcript is updated without losing the count of its earlier part")
    func incrementalUpdate() async throws {
        let fixture = try Fixture()
        let file = try fixture.transcript(
            "s",
            in: fixture.rootPath,
            lines: [Lines.user("u1", "Start", cwd: fixture.rootPath)]
        )
        let store = fixture.store()
        #expect(await store.sessions(in: [fixture.root]).first?.messageCount == 1)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        // The line arrives in two writes, as a live session may leave it half written.
        let added = Lines.assistant("a1", parent: "u1", "Reply", cwd: fixture.rootPath) + "\n"
        try handle.write(contentsOf: Data(added.prefix(20).utf8))
        try handle.close()
        #expect(await store.sessions(in: [fixture.root]).first?.messageCount == 1)

        let rest = try FileHandle(forWritingTo: file)
        try rest.seekToEnd()
        try rest.write(contentsOf: Data((added.dropFirst(20) + #"{"type":"ai-title","aiTitle":"Named"}"# + "\n").utf8))
        try rest.close()
        let session = try #require(await store.sessions(in: [fixture.root]).first)
        #expect(session.messageCount == 2)
        #expect(session.title == "Named")

        try Data((Lines.user("u9", "Rewritten", cwd: fixture.rootPath) + "\n").utf8).write(to: file)
        let rewritten = try #require(await store.sessions(in: [fixture.root]).first)
        #expect(rewritten.messageCount == 1)
        #expect(rewritten.title == "Rewritten")
    }

    @Test("A transcript longer than the head and shorter than the tail is indexed")
    func midSize() async throws {
        let fixture = try Fixture()
        let long = String(repeating: "x", count: 100 * 1024)
        let filler = Lines.assistant("a1", parent: "u1", long, cwd: fixture.rootPath)
        try fixture.transcript(
            "mid",
            in: fixture.rootPath,
            lines: [Lines.user("u1", "Start", cwd: fixture.rootPath), filler]
        )
        let sessions = await fixture.store().sessions(in: [fixture.root])
        #expect(sessions.map(\.title) == ["Start"])
    }

    @Test("A deleted transcript leaves the index")
    func deleted() async throws {
        let fixture = try Fixture()
        let file = try fixture.transcript(
            "s",
            in: fixture.rootPath,
            lines: [Lines.user("u1", "Start", cwd: fixture.rootPath)]
        )
        let store = fixture.store()
        #expect(await store.sessions(in: [fixture.root]).count == 1)
        try FileManager.default.removeItem(at: file)
        #expect(await store.sessions(in: [fixture.root]).isEmpty)
    }

    @Test("Calls at once read each transcript once; cancelling the first leaves the read to the other")
    func sharedRead() async throws {
        let fixture = try Fixture()
        for id in ["a", "b"] {
            let lines = [Lines.user("u1", "Task \(id)", cwd: fixture.rootPath)]
            try fixture.transcript(id, in: fixture.rootPath, lines: lines)
        }
        let gate = ReadGate(holding: 2)
        let store = ClaudeSessions(
            home: ClaudeFolders(root: fixture.home.root),
            watcher: fixture.watcher,
            follower: fixture.watcher,
            willRead: gate.read
        )
        let first = Task { await store.sessions(in: [fixture.root]) }
        #expect(await eventually { await gate.reads.count == 2 })
        try fixture.transcript("c", in: fixture.rootPath, lines: [Lines.user("u1", "Task c", cwd: fixture.rootPath)])
        let second = Task { await store.sessions(in: [fixture.root]) }
        // The second call lists the transcripts and joins the reads in one turn of the actor, so
        // once it reads c, it waits for a and b already.
        #expect(await eventually { await gate.reads.contains("c.jsonl") })
        first.cancel()
        await gate.release()

        #expect(Set(await second.value.map(\.id)) == ["a", "b", "c"])
        #expect(Set(await first.value.map(\.id)) == ["a", "b"])
        #expect(await gate.reads.sorted() == ["a.jsonl", "b.jsonl", "c.jsonl"])
        #expect(await gate.cancelledHeld == [false, false])
        #expect(Set(await store.sessions(in: [fixture.root]).map(\.id)) == ["a", "b", "c"])
        #expect(await gate.reads.count == 3)
    }

    @Test("A call after a transcript changed reads it anew, without waiting for a read started before the change")
    func changedDuringRead() async throws {
        let fixture = try Fixture()
        let file = try fixture.transcript(
            "s",
            in: fixture.rootPath,
            lines: [Lines.user("u1", "Start", cwd: fixture.rootPath)]
        )
        let gate = ReadGate(holding: 1)
        let store = ClaudeSessions(
            home: ClaudeFolders(root: fixture.home.root),
            watcher: fixture.watcher,
            follower: fixture.watcher,
            willRead: gate.read
        )
        let early = Task { await store.sessions(in: [fixture.root]) }
        #expect(await eventually { await gate.reads.count == 1 })

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"{"type":"ai-title","aiTitle":"Named"}"# + "\n").utf8))
        try handle.close()
        #expect(await store.sessions(in: [fixture.root]).map(\.title) == ["Named"])

        await gate.release()
        // The read started first ends last: its call gets the newer entry, which its older one does not replace.
        #expect(await early.value.map(\.title) == ["Named"])
        #expect(await store.sessions(in: [fixture.root]).map(\.title) == ["Named"])
        #expect(await gate.reads == ["s.jsonl", "s.jsonl"])
    }

    @Test("Rename appends a custom-title record, after a newline the file was missing")
    func rename() async throws {
        let fixture = try Fixture()
        let id = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        let file = try fixture.temp.write(
            Lines.user("u1", "Start", cwd: fixture.rootPath),
            to: "claude/projects/\(fixture.folderName(fixture.rootPath))/\(id).jsonl"
        )
        let store = fixture.store()
        let session = try #require(await store.sessions(in: [fixture.root]).first)
        try await store.rename(session, to: "  Better\n name ")

        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(
            text.hasSuffix("\n{\"customTitle\":\"Better name\",\"sessionId\":\"\(id)\",\"type\":\"custom-title\"}\n")
        )
        let renamed = try #require(await store.sessions(in: [fixture.root]).first)
        #expect(renamed.title == "Better name")
        #expect(renamed.titleSource == .custom)
        #expect(renamed.messageCount == 1)

        await #expect(throws: SessionStoreError.emptyTitle) { try await store.rename(session, to: " \n") }
    }

    @Test("Rename writes only a transcript one folder under the projects, by a UUID, through no link")
    func renameRefusesOtherFiles() async throws {
        let fixture = try Fixture()
        let id = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        try fixture.temp.write(
            Lines.user("u1", "Start", cwd: fixture.rootPath),
            to: "claude/projects/\(fixture.folderName(fixture.rootPath))/\(id).jsonl"
        )
        let store = fixture.store()
        let session = try #require(await store.sessions(in: [fixture.root]).first)
        let outside = try fixture.temp.write("keep\n", to: "elsewhere/\(id).jsonl")
        let projects = fixture.home.root.appending(path: "projects")
        let linked = projects.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside.deletingLastPathComponent())
        let deep = try fixture.temp.write("keep\n", to: "claude/projects/a/b/\(id).jsonl")
        let fileLink = projects.appending(path: "other/\(id).jsonl")
        try FileManager.default.createDirectory(
            at: fileLink.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: outside)

        var named = session
        named.id = "s"
        for forged in [
            outside, linked.appending(path: "\(id).jsonl"), deep, fileLink,
            projects.appending(path: "x/../../../elsewhere/\(id).jsonl"),
        ] {
            var changed = session
            changed.transcript = forged
            await #expect(throws: SessionStoreError.self, "\(forged)") { try await store.rename(changed, to: "Hi") }
        }
        await #expect(throws: SessionStoreError.self) { try await store.rename(named, to: "Hi") }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "keep\n")
        #expect(try String(contentsOf: deep, encoding: .utf8) == "keep\n")
    }

    @Test("A whole transcript is parsed")
    func transcript() async throws {
        let fixture = try Fixture()
        let file = try fixture.transcript(
            "s",
            in: fixture.rootPath,
            lines: [
                Lines.user("u1", "Hello", cwd: fixture.rootPath),
                Lines.assistant("a1", parent: "u1", "Hi", cwd: fixture.rootPath),
            ]
        )
        let items = try await fixture.store().transcript(at: file)
        #expect(items.count == 2)
        #expect(items.last == .answer(markdown: "Hi"))
        await #expect(throws: SessionStoreError.self) {
            try await fixture.store().transcript(at: fixture.root.appending(path: "missing.jsonl"))
        }
    }

    @Test("Following a transcript gives the existing part, then follows from its end")
    func follow() async throws {
        let fixture = try Fixture()
        let first = Lines.user("u1", "Hello", cwd: fixture.rootPath) + "\n"
        let file = try fixture.temp.write(first, to: "claude/projects/x/s.jsonl")
        let store = fixture.store()
        var updates = store.followTranscript(at: file).makeAsyncIterator()

        #expect(try await updates.next()?.count == 1)
        // The existing part is given before the follow starts: an append sent sooner would reach no stream.
        #expect(await eventually { fixture.watcher.follows.map(\.1) == [UInt64(first.utf8.count)] })
        let reply = Lines.assistant("a1", parent: "u1", "Hi", cwd: fixture.rootPath) + "\n"
        fixture.watcher.send(.appended(Data(reply.utf8), offset: UInt64(first.utf8.count)))
        #expect(try await updates.next()?.last == .answer(markdown: "Hi"))
        fixture.watcher.send(.truncated)
        #expect(try await updates.next()?.isEmpty == true)
    }

    @Test("Updates come now and after a change in the project's transcript folders only")
    func updates() async throws {
        let fixture = try Fixture()
        let file = try fixture.transcript(
            "s",
            in: fixture.rootPath,
            lines: [Lines.user("u1", "Start", cwd: fixture.rootPath)]
        )
        let store = fixture.store()
        var updates = store.sessionUpdates(in: SessionScope(directories: [fixture.root])).makeAsyncIterator()
        #expect(try #require(await updates.next()).first?.messageCount == 1)
        #expect(await eventually { fixture.watcher.changeStreamCount == 1 })
        #expect(fixture.watcher.watchedRoots.withLock { $0 } == [fixture.home.projects])

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(
            contentsOf: Data((Lines.assistant("a1", parent: "u1", "Hi", cwd: fixture.rootPath) + "\n").utf8)
        )
        try handle.close()
        fixture.watcher.send([FileEvent(path: "/elsewhere/-other/x.jsonl", flags: .modified)])
        fixture.watcher.send([FileEvent(path: file.path(percentEncoded: false), flags: .modified)])
        #expect(try #require(await updates.next()).first?.messageCount == 2)
    }

    @Test("Live sessions are read from the registry; dead pids and broken files are left out")
    func liveSessions() async throws {
        let fixture = try Fixture()
        try fixture.temp.write(
            #"{"pid":101,"sessionId":"alive","cwd":"/w","status":"busy","kind":"interactive","startedAt":1791823872619}"#,
            to: "claude/sessions/101.json"
        )
        try fixture.temp.write(#"{"pid":102,"sessionId":"dead"}"#, to: "claude/sessions/102.json")
        try fixture.temp.write("{broken", to: "claude/sessions/103.json")
        try fixture.temp.write("key", to: "claude/sessions/101.abc.key")

        let live = await fixture.store(alive: [101, 103]).liveSessions()
        #expect(live.map(\.sessionID) == ["alive"])
        #expect(live.first?.status == .busy)
        #expect(
            await ClaudeSessions(
                home: ClaudeFolders(root: fixture.root),
                watcher: fixture.watcher,
                follower: fixture.watcher
            ).liveSessions()
                .isEmpty
        )
    }

    @Test("A transcript is found in any folder of sessions, its own folder gone; an id that is not a UUID never is")
    func hasTranscript() async throws {
        let fixture = try Fixture()
        let id = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"
        let line = Lines.user("u1", "Task", cwd: fixture.worktreePath, at: "2026-10-01T10:00:00.000Z")
        try fixture.transcript(id, in: fixture.worktreePath, lines: [line])
        try fixture.transcript("../escape", in: fixture.worktreePath, lines: ["{}"])
        // The working directory is gone, as a deleted workspace's is.
        try FileManager.default.removeItem(at: fixture.worktree)
        let store = fixture.store()
        #expect(await store.hasTranscript(ofSession: id) == true)
        #expect(await store.hasTranscript(ofSession: "0b1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b") == false)
        #expect(await store.hasTranscript(ofSession: "../escape") == false)
    }

    @Test("A live session's title is read from its transcript, in its folder or one it moved to")
    func title() async throws {
        let fixture = try Fixture()
        let id = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"
        let moved = "7a2d8b4f-3c5e-4f90-8b12-4d6e8f0a2b3c"
        let prompt = Lines.user("u1", "Fix the login page", cwd: fixture.rootPath, at: "2026-10-01T10:00:00.000Z")
        try fixture.transcript(id, in: fixture.rootPath, lines: [prompt])
        try fixture.transcript(
            moved,
            in: fixture.worktreePath,
            lines: [prompt, #"{"type":"ai-title","aiTitle":"Login"}"#]
        )
        let store = fixture.store()
        #expect(
            await store.title(ofSession: id, in: fixture.root)
                == SessionTitle(text: "Fix the login page", source: .firstPrompt)
        )
        #expect(
            await store.title(ofSession: moved, in: fixture.root) == SessionTitle(text: "Login", source: .generated)
        )
        #expect(await store.title(ofSession: "0b1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b", in: fixture.root) == nil)
        #expect(await store.title(ofSession: "../escape", in: fixture.root) == nil)
    }
}

/// The index of transcripts a store keeps on disk between launches.
@Suite("Session index on disk", .hangGuard)
struct SessionIndexTests {
    private struct Indexed {
        let fixture: Fixture
        let file: URL

        init() throws {
            fixture = try Fixture()
            file = fixture.temp.url.appending(path: "support/\(SessionIndexFile.fileName)")
        }

        func store(
            gate: ReadGate? = nil,
            build: String = "1.0 build",
            quiet: Duration = .seconds(60)
        ) -> ClaudeSessions {
            ClaudeSessions(
                home: ClaudeFolders(root: fixture.home.root),
                watcher: fixture.watcher,
                follower: fixture.watcher,
                index: SessionIndexFile(url: file, build: build, quiet: quiet),
                willRead: { await gate?.read($0) }
            )
        }

        /// Changes the file as a launch `days` later would see it: its folders listed `days` earlier.
        func age(by days: Double) throws {
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            let folders = try #require(object["folders"] as? [String: Double])
            object["folders"] = folders.mapValues { $0 - days * 24 * 60 * 60 }
            try JSONSerialization.data(withJSONObject: object).write(to: file)
        }

        /// A launch that lists the project and quits.
        func launch() async -> [SessionSummary] {
            let store = store()
            let sessions = await store.sessions(in: [fixture.root])
            await store.saveIndex()
            return sessions
        }

        /// The transcripts the file lists, and its format.
        func saved() throws -> (version: Int, paths: Set<String>) {
            try Self.saved(file)
        }

        static func saved(_ file: URL) throws -> (version: Int, paths: Set<String>) {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            let transcripts = object?["transcripts"] as? [[String: Any]] ?? []
            return (
                object?["version"] as? Int ?? 0,
                Set(transcripts.compactMap { ($0["path"] as? String).map { URL(filePath: $0).lastPathComponent } })
            )
        }

        func write(_ lines: [String], to file: URL) throws {
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        }

        func append(_ text: String, to file: URL) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        }
    }

    @Test("A later launch lists the sessions from the index without reading a transcript")
    func reloaded() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        try indexed.fixture.transcript(
            "b",
            in: path,
            lines: [
                Lines.user("u1", "Task b", cwd: path),
                Lines.assistant("a1", parent: "u1", "Done", cwd: path),
                #"{"type":"ai-title","aiTitle":"Named b"}"#,
            ]
        )
        let first = await indexed.launch()
        #expect(first.count == 2)

        let gate = ReadGate(holding: 0)
        let store = indexed.store(gate: gate)
        #expect(await store.sessions(in: [indexed.fixture.root]) == first)
        #expect(await gate.reads.isEmpty)
    }

    @Test("A transcript changed since the index was written is read again, whatever the index says")
    func changedSince() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        let file = try indexed.fixture.transcript("s", in: path, lines: [Lines.user("u1", "Start", cwd: path)])
        try indexed.fixture.transcript("t", in: path, lines: [Lines.user("u1", "Other", cwd: path)])
        #expect(await indexed.launch().map(\.title).sorted() == ["Other", "Start"])

        // The same size, a new date.
        try indexed.write([Lines.user("u1", "Again", cwd: path)], to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 60)],
            ofItemAtPath: file.path(percentEncoded: false)
        )
        let gate = ReadGate(holding: 0)
        #expect(
            await indexed.store(gate: gate).sessions(in: [indexed.fixture.root]).map(\.title).sorted() == [
                "Again", "Other",
            ]
        )
        #expect(await gate.reads == ["s.jsonl"])
    }

    @Test("A transcript that grew since the index counts its messages on from where the index stopped")
    func appendedSince() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        let user = Lines.user("u1", "Start", cwd: path)
        let reply = Lines.assistant("a1", parent: "u1", "Working", cwd: path)
        let file = try indexed.fixture.transcript("s", in: path, lines: [user])
        // The index is written while the last line is still being written.
        try indexed.append(String(reply.prefix(20)), to: file)
        #expect(await indexed.launch().map(\.messageCount) == [1])

        try indexed.append(String(reply.dropFirst(20)) + "\n" + Lines.user("u2", "More", cwd: path) + "\n", to: file)
        let sessions = await indexed.store().sessions(in: [indexed.fixture.root])
        #expect(sessions.map(\.messageCount) == [3])
        #expect(sessions == (await indexed.fixture.store().sessions(in: [indexed.fixture.root])))
    }

    @Test("A transcript rewritten bigger since the index is counted from the start, not on from the index")
    func rewrittenSince() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        let file = try indexed.fixture.transcript(
            "s",
            in: path,
            lines: (1...3).map { Lines.user("u\($0)", "Prompt \($0)", cwd: path) }
        )
        #expect(await indexed.launch().map(\.messageCount) == [3])

        let note = Lines.json(["type": "system", "content": String(repeating: "x", count: 2000), "cwd": path])
        try indexed.write([note, Lines.user("u9", "Only", cwd: path)], to: file)
        #expect(await indexed.store().sessions(in: [indexed.fixture.root]).map(\.messageCount) == [1])
    }

    @Test("Deleted transcripts of a listed folder leave the index at once")
    func deletedSince() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        let b = try indexed.fixture.transcript("b", in: path, lines: [Lines.user("u1", "Task b", cwd: path)])
        #expect(await indexed.launch().count == 2)
        #expect(try indexed.saved().paths == ["a.jsonl", "b.jsonl"])

        try FileManager.default.removeItem(at: b)
        #expect(await indexed.launch().map(\.id) == ["a"])
        #expect(try indexed.saved().paths == ["a.jsonl"])
    }

    @Test("Entries of a folder no launch listed for 30 days leave the index; those listed sooner stay")
    func unlistedFolder() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        let other = indexed.fixture.worktreePath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        try indexed.fixture.transcript("c", in: other, lines: [Lines.user("u1", "Task c", cwd: other)])
        let store = indexed.store()
        #expect(await store.sessions(in: [indexed.fixture.root, indexed.fixture.worktree]).count == 2)
        await store.saveIndex()

        try indexed.age(by: 29)
        #expect(await indexed.launch().map(\.id) == ["a"])
        #expect(try indexed.saved().paths == ["a.jsonl", "c.jsonl"])

        try indexed.age(by: 2)
        let gate = ReadGate(holding: 0)
        let later = indexed.store(gate: gate)
        #expect(await later.sessions(in: [indexed.fixture.root]).map(\.id) == ["a"])
        await later.saveIndex()
        #expect(try indexed.saved().paths == ["a.jsonl"])
        #expect(await gate.reads.isEmpty)
    }

    @Test("A transcript dated back since the index, as from a backup, shows what it holds now")
    func datedBack() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        let file = try indexed.fixture.transcript("s", in: path, lines: [Lines.user("u1", "Start", cwd: path)])
        #expect(await indexed.launch().map(\.title) == ["Start"])

        try indexed.write([Lines.user("u1", "Restored from a backup", cwd: path)], to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -86_400)],
            ofItemAtPath: file.path(percentEncoded: false)
        )
        let store = indexed.store()
        #expect(await store.sessions(in: [indexed.fixture.root]).map(\.title) == ["Restored from a backup"])
        #expect(await store.sessions(in: [indexed.fixture.root]).map(\.title) == ["Restored from a backup"])
    }

    @Test("An index written by another build of the app is dropped")
    func otherBuild() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        _ = await indexed.launch()

        let gate = ReadGate(holding: 0)
        let store = indexed.store(gate: gate, build: "1.1 build")
        #expect(await store.sessions(in: [indexed.fixture.root]).map(\.title) == ["Task a"])
        #expect(await gate.reads == ["a.jsonl"])
    }

    @Test("The index file is owner-only, also when it replaces one others could read")
    func ownerOnly() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        try FileManager.default.createDirectory(
            at: indexed.file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: indexed.file)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: indexed.file.path(percentEncoded: false)
        )
        _ = await indexed.launch()
        let attributes = try FileManager.default.attributesOfItem(atPath: indexed.file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try indexed.saved().paths == ["a.jsonl"])
    }

    @Test(
        "An index of another format is dropped and every transcript is read",
        arguments: [
            #"{"version":999,"transcripts":[]}"#,
            #"{"version":2,"build":"1.0 build","folders":{},"transcripts":[{"path":"/x.jsonl"}]}"#,
            "not an index {",
            "",
        ]
    )
    func unusable(contents: String) async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        try FileManager.default.createDirectory(
            at: indexed.file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: indexed.file)

        let gate = ReadGate(holding: 0)
        let store = indexed.store(gate: gate)
        #expect(await store.sessions(in: [indexed.fixture.root]).map(\.title) == ["Task a"])
        #expect(await gate.reads == ["a.jsonl"])
        await store.saveIndex()
        #expect(try indexed.saved().version == SessionIndexFile.Versions.allCases.last?.rawValue)
        #expect(try indexed.saved().paths == ["a.jsonl"])
    }

    @Test("Two calls at once on a launch with an index read only the changed transcript, once")
    func coldCallsAtOnce() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        for id in ["a", "b", "c"] {
            try indexed.fixture.transcript(id, in: path, lines: [Lines.user("u1", "Task \(id)", cwd: path)])
        }
        _ = await indexed.launch()
        let changed = indexed.fixture.temp.url.appending(
            path: "claude/projects/\(indexed.fixture.folderName(path))/b.jsonl"
        )
        try indexed.append(#"{"type":"ai-title","aiTitle":"Renamed b"}"# + "\n", to: changed)

        let gate = ReadGate(holding: 0)
        let store = indexed.store(gate: gate)
        async let count = store.sessions(in: [indexed.fixture.root])
        async let list = store.sessions(in: [indexed.fixture.root])
        let (first, second) = await (count, list)
        #expect(Set(first.map(\.title)) == ["Task a", "Renamed b", "Task c"])
        #expect(second == first)
        #expect(await gate.reads == ["b.jsonl"])
    }

    @Test("The index is written after a pause, without a call to save it")
    func writtenAfterPause() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        let store = indexed.store(quiet: .milliseconds(50))
        #expect(await store.sessions(in: [indexed.fixture.root]).count == 1)
        let file = indexed.file
        #expect(await eventually { (try? Indexed.saved(file).paths) == ["a.jsonl"] })
    }

    @Test("A change soon after a write waits for the shortest time between writes, or for quitting")
    func minimumInterval() async throws {
        let indexed = try Indexed()
        let path = indexed.fixture.rootPath
        try indexed.fixture.transcript("a", in: path, lines: [Lines.user("u1", "Task a", cwd: path)])
        let store = indexed.store(quiet: .milliseconds(10))
        #expect(await store.sessions(in: [indexed.fixture.root]).count == 1)
        let file = indexed.file
        #expect(await eventually { (try? Indexed.saved(file).paths) == ["a.jsonl"] })

        try indexed.fixture.transcript("b", in: path, lines: [Lines.user("u1", "Task b", cwd: path)])
        #expect(await store.sessions(in: [indexed.fixture.root]).count == 2)
        // Nothing to wait for: the point is that no write comes, many times the quiet time later.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try indexed.saved().paths == ["a.jsonl"])
        await store.saveIndex()
        #expect(try indexed.saved().paths == ["a.jsonl", "b.jsonl"])
    }
}
