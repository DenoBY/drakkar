import DrakkarCore
import Foundation
import Testing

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

    var rootPath: String { ClaudeHome.plainPath(of: root) }
    var worktreePath: String { ClaudeHome.plainPath(of: worktree) }

    func folderName(_ path: String) -> String {
        ProjectFolderName.encode(path)
    }

    @discardableResult
    func transcript(_ id: String, in path: String, lines: [String]) throws -> URL {
        try temp.write(lines.joined(separator: "\n") + "\n", to: "claude/projects/\(folderName(path))/\(id).jsonl")
    }

    func store(alive: Set<Int32> = []) -> ClaudeSessionStore {
        ClaudeSessionStore(home: home, watcher: watcher) { alive.contains($0.pid) }
    }
}

@Suite("Claude session store", .timeLimit(.minutes(1)))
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

    @Test("Rename appends a custom-title record, after a newline the file was missing")
    func rename() async throws {
        let fixture = try Fixture()
        let file = try fixture.temp.write(
            Lines.user("u1", "Start", cwd: fixture.rootPath),
            to: "claude/projects/\(fixture.folderName(fixture.rootPath))/s.jsonl"
        )
        let store = fixture.store()
        let session = try #require(await store.sessions(in: [fixture.root]).first)
        try await store.rename(session, to: "  Better\n name ")

        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.hasSuffix("\n{\"customTitle\":\"Better name\",\"sessionId\":\"s\",\"type\":\"custom-title\"}\n"))
        let renamed = try #require(await store.sessions(in: [fixture.root]).first)
        #expect(renamed.title == "Better name")
        #expect(renamed.titleSource == .custom)
        #expect(renamed.messageCount == 1)

        await #expect(throws: SessionStoreError.emptyTitle) { try await store.rename(session, to: " \n") }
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
        #expect(fixture.watcher.follows.map(\.1) == [UInt64(first.utf8.count)])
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
            await ClaudeSessionStore(home: ClaudeHome(root: fixture.root), watcher: fixture.watcher).liveSessions()
                .isEmpty
        )
    }

    @Test("A transcript moves, with the folder beside it, to where sessions of the new working directory are")
    func moveTranscript() async throws {
        let fixture = try Fixture()
        let id = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"
        let line = Lines.user("u1", "Task", cwd: fixture.worktreePath, at: "2026-10-01T10:00:00.000Z")
        let file = try fixture.transcript(id, in: fixture.worktreePath, lines: [line])
        let source = file.deletingLastPathComponent()
        try fixture.temp.write("{}\n", to: "claude/projects/\(fixture.folderName(fixture.worktreePath))/\(id)/a.jsonl")
        // The working directory is gone, as a deleted workspace's is.
        try FileManager.default.removeItem(at: fixture.worktree)
        let store = fixture.store()

        try await store.moveTranscript(of: id, from: fixture.worktree, to: fixture.root)
        let target = try #require(fixture.home.projectFolders(for: fixture.root).first)
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
        #expect(exists(target.appending(path: "\(id).jsonl")))
        #expect(exists(target.appending(path: "\(id)/a.jsonl")))
        #expect(!exists(file))
        #expect(!exists(source.appending(path: id)))
        #expect(await store.sessions(in: [fixture.root]).map(\.id) == [id])
        // Already there: nothing to move, nothing to report.
        try await store.moveTranscript(of: id, from: fixture.worktree, to: fixture.root)
        #expect(exists(target.appending(path: "\(id).jsonl")))
    }

    @Test("A transcript that is nowhere, or an id that is not a UUID, is not found")
    func moveMissingTranscript() async throws {
        let fixture = try Fixture()
        let store = fixture.store()
        let id = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"
        await #expect(throws: SessionStoreError.transcriptNotFound) {
            try await store.moveTranscript(of: id, from: fixture.worktree, to: fixture.root)
        }
        try fixture.transcript("../escape", in: fixture.worktreePath, lines: ["{}"])
        await #expect(throws: SessionStoreError.transcriptNotFound) {
            try await store.moveTranscript(of: "../escape", from: fixture.worktree, to: fixture.root)
        }
    }

    @Test("The liveness check sees this process and not a free pid")
    func processAlive() {
        #expect(ClaudeSessionStore.isProcessAlive(getpid()))
        #expect(!ClaudeSessionStore.isProcessAlive(0))
        #expect(!ClaudeSessionStore.isProcessAlive(-1))
    }
}
