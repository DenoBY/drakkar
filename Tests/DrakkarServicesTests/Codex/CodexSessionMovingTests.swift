import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// Codex's sessions between two of its folders, through `Scripts/fake-codex.sh`.
@Suite("Codex's sessions that move with a workspace", .hangGuard)
struct CodexSessionMovingTests {
    private let mac: Machine
    private let server: Machine

    init() throws {
        mac = try Machine()
        server = try Machine()
    }

    @Test("A session goes on in the new folder under its name, its subagent with it, another folder's stays")
    func moves() async throws {
        try mac.add("a", name: "Cart totals")
        try mac.add("b", parent: "a")
        try mac.add("c", in: URL(filePath: "/other"))
        let move = UUID()
        let laid = try await send(from: mac, to: server, as: move)

        #expect(laid.transcripts[Machine.id("a")] == server.file("a"))
        let listed = try await server.listed()
        #expect(listed.map(\.id) == [Machine.id("a")])
        #expect(listed.first?.name == "Cart totals")
        #expect(listed.first.map { PathKey.normalized($0.folder) } == PathKey.normalized(server.workspace))
        #expect(server.exists("b"))
        #expect(server.mover.sessions(laidBy: move) == [Machine.id("a")])

        try await mac.mover.release(move)
        #expect(!mac.exists("a") && !mac.exists("b") && mac.exists("c"))
        #expect(mac.trashed.count == 2)
    }

    @Test("Every subagent goes, also past the hundred Codex lists at once")
    func manySubagents() async throws {
        try mac.add("a")
        let subagents = (1...101).map { "b\($0)" }
        for subagent in subagents { try mac.add(subagent, parent: "a") }
        let move = UUID()
        try await send(from: mac, to: server, as: move)

        #expect(subagents.allSatisfy(server.exists))
    }

    @Test("A session Codex does not open there is taken back with the ones before it")
    func refused() async throws {
        try mac.add("a")
        try mac.add("b", prompt: "stays")
        let move = UUID()
        await #expect(throws: MoveRefusal.sessionNotOpened("Codex refused: failed to load configuration")) {
            try await send(from: mac, to: server, as: move)
        }
        try await server.mover.abort(move)
        try await mac.mover.abort(move)
        #expect(!server.exists("a") && !server.exists("b"))
        #expect(mac.exists("a") && mac.exists("b"))
    }

    @Test("An open session does not move")
    func open() async throws {
        try mac.add("a")
        let locks = CodexFolders(root: mac.home).openSessions
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        let lock = locks.appending(path: "\(Machine.id("a")).lock").path(percentEncoded: false)
        let descriptor = Darwin.open(lock, O_CREAT | O_RDWR, 0o600)
        try #require(flock(descriptor, LOCK_EX) == 0)
        await #expect(throws: MoveRefusal.sessionRunning(Machine.id("a"))) {
            try await send(from: mac, to: server, as: UUID())
        }
        close(descriptor)
        _ = try await send(from: mac, to: server, as: UUID())
    }

    @Test(
        "A fork takes along the session it began in, which stays, and the next fork of it grows the copy put aside there"
    )
    func fork() async throws {
        let other = URL(filePath: "/other")
        try mac.add("a", in: other)
        try mac.add("b", forkOf: "a")
        let move = UUID()
        _ = try await send(from: mac, to: server, as: move)
        try await mac.mover.release(move)
        #expect(mac.exists("a") && !mac.exists("b"))
        #expect(server.archived("a") == mac.bytes("a") && !server.exists("a"))

        try mac.add("a", in: other)
        try mac.add("c", forkOf: "a")
        let next = UUID()
        let before = server.archived("a")
        _ = try await send(from: mac, to: server, as: next)
        #expect(server.archived("a") == mac.bytes("a"))
        try await server.mover.abort(next)
        #expect(server.archived("a") == before)
        #expect(server.exists("b") && !server.exists("c"))
    }

    @Test("A session follows its fork to the machine, and the fork follows it", arguments: [true, false])
    func forkAndItsSession(forkGoesFirst: Bool) async throws {
        let main = mac.workspace.deletingLastPathComponent().appending(path: "ws-2", directoryHint: .isDirectory)
        try mac.add("a", in: main)
        try mac.add("b", forkOf: "a")
        for workspace in forkGoesFirst ? [mac.workspace, main] : [main, mac.workspace] {
            let move = UUID()
            _ = try await send(from: mac, to: server, as: move, workspace: workspace)
            try await mac.mover.release(move)
        }
        #expect(server.exists("a") && server.exists("b") && !server.isPutAside("a"))
        #expect(!mac.exists("a") && !mac.exists("b"))
    }

    @Test(
        "Nothing but the session files that move is laid in Codex's folder",
        arguments: [
            "rules/x.rules", "hooks.json", "sessions/2026/12/26/x.jsonl", "sessions/../rules/x.rules",
            "skills/rollout-2026-12-26T09-00-00-019b57a8-3c1d-7f02-9c55-00000000000a.jsonl",
        ],
        [true, false]
    )
    func foreignFile(path: String, withSession: Bool) async throws {
        let move = UUID()
        try server.moves.make(move)
        let source = server.folder.url.appending(path: "planted")
        try Data("planted".utf8).write(to: source)
        let hash = try #require(try MoveSnapshot.fileEntry(source, sha256: server.mover.platform.sha256))
        let writer = try MovePackWriter(
            at: server.moves.part(.sessions, of: move),
            sha256: server.mover.platform.sha256
        )
        try writer.add(.file, path: "codex/\(path)", mode: 0o600, file: source)
        _ = writer.finish()
        let part = MovedAgentSessions(
            agent: .codex,
            sessions: withSession ? [MovedSession(id: Machine.id("a"))] : [],
            files: [path: hash]
        )
        await #expect(throws: MoveRefusal.damaged) {
            try await server.mover.import(move, workspace: server.workspace, workspaceID: UUID(), parts: [part])
        }
        let left = FileManager.default.enumerator(atPath: server.home.path(percentEncoded: false))
        #expect(left?.contains { ($0 as? String)?.hasSuffix((path as NSString).lastPathComponent) == true } == false)
    }

    @Test("A cleanup that failed is done by the next, one copy of each session in the trash")
    func cleanupAgain() async throws {
        for name in ["a", "b", "c"] { try mac.add(name) }
        try mac.add("d", in: URL(filePath: "/other"), forkOf: "a")
        let move = UUID()
        _ = try await send(from: mac, to: server, as: move)
        mac.isCodexGone.withLock { $0 = true }
        await #expect(throws: MoveRefusal.self) { try await mac.mover.release(move) }
        #expect(mac.trashed.isEmpty)
        mac.isCodexGone.withLock { $0 = false }
        try mac.putAside("a")
        try await mac.mover.release(move)
        #expect(mac.isPutAside("a") && !mac.exists("b") && !mac.exists("c"))
        #expect(mac.trashed.count == 2)
    }

    @Test("Without Codex the workspace leaves its sessions, and only its own are told")
    func sessionsWithoutCodex() async throws {
        try mac.add("a", in: URL(filePath: "/other"))
        mac.isCodexGone.withLock { $0 = true }
        #expect(await mac.mover.agentsLeavingSessions(of: mac.workspace).isEmpty)
        try mac.add("b")
        #expect(await mac.mover.agentsLeavingSessions(of: mac.workspace) == [.codex])
        mac.isCodexGone.withLock { $0 = false }
        #expect(await mac.mover.agentsLeavingSessions(of: mac.workspace).isEmpty)
    }

    @Test("The permissions of a session are those it had last, also after it went back to an earlier turn")
    func lastSettings() throws {
        let day = try mac.folder.folder("codex/sessions/2026/12/26")
        let id = Machine.id("a")
        func settings(_ profile: String) -> String {
            #"{"payload":{"type":"thread_settings_applied","thread_id":"\#(id)","thread_settings":"#
                + #"{"active_permission_profile":{"id":"\#(profile)"}}}}"# + "\n"
        }
        let first = day.appending(path: "rollout-2026-12-26T09-00-00-\(id).jsonl")
        let second = day.appending(path: "rollout-2026-12-26T10-00-00-\(id)_\(Machine.id("f")).jsonl")
        let folders = CodexFolders(root: mac.home)
        try Data(settings(":workspace").utf8).write(to: first)
        try Data("{}\n".utf8).write(to: second)
        #expect(folders.lastPermissionProfile(ofSession: id) == ":workspace")
        try Data(settings(":read-only").utf8).write(to: second)
        #expect(folders.lastPermissionProfile(ofSession: id) == ":read-only")
    }

    @Test("What a session said there before the move is taken back stays")
    func grownAndGoneOn() async throws {
        try mac.add("a")
        try mac.add("b", in: URL(filePath: "/other"), forkOf: "a")
        let there = UUID()
        _ = try await send(from: mac, to: server, as: there)
        try await mac.mover.release(there)
        let back = UUID()
        _ = try await send(from: server, to: mac, as: back)
        try mac.add("a", prompt: "Went on")
        let wentOn = mac.bytes("a")
        try await mac.mover.abort(back)
        #expect(mac.archived("a") == wentOn)
    }

    @Test("A session another here was forked from is put aside, and comes back into the same file")
    func comesBack() async throws {
        try mac.add("a")
        try mac.add("b", in: URL(filePath: "/other"), forkOf: "a")
        let there = UUID()
        _ = try await send(from: mac, to: server, as: there)
        let kept = mac.bytes("a")
        try await mac.mover.release(there)
        #expect(!mac.exists("a") && mac.isPutAside("a"))

        let failed = UUID()
        _ = try await send(from: server, to: mac, as: failed)
        try await mac.mover.abort(failed)
        #expect(!mac.exists("a") && mac.isPutAside("a"))

        let back = UUID()
        _ = try await send(from: server, to: mac, as: back)
        try await server.mover.release(back)
        #expect(mac.exists("a") && !mac.isPutAside("a") && !server.exists("a"))
        #expect(kept.map { mac.bytes("a")?.starts(with: $0) == true } == true)
        #expect(try await mac.listed().map(\.id).contains(Machine.id("a")))
    }

    @Test("A session the machine has already is not laid over")
    func taken() async throws {
        try mac.add("a")
        try server.add("a", prompt: "Mine")
        let mine = server.bytes("a")
        await #expect(throws: MoveRefusal.sessionTaken(Machine.id("a"))) {
            try await send(from: mac, to: server, as: UUID())
        }
        #expect(server.bytes("a") == mine)
    }

    @discardableResult
    private func send(from source: Machine, to target: Machine, as move: UUID, workspace: URL? = nil)
        async throws -> SessionsImport
    {
        let export = try await source.mover.export(move, workspace: workspace ?? source.workspace, workspaceID: UUID())
        try target.moves.make(move)
        let part = target.moves.part(.sessions, of: move)
        try? FileManager.default.removeItem(at: part)
        try FileManager.default.copyItem(at: source.moves.part(.sessions, of: move), to: part)
        return try await target.mover.import(
            move,
            workspace: target.workspace,
            workspaceID: UUID(),
            parts: export.parts
        )
    }
}

private final class ProtectedFlag: Sendable {
    private let value = Mutex(false)

    func withLock<Result: Sendable>(_ body: (inout Bool) -> Result) -> Result {
        value.withLock { value in body(&value) }
    }
}

private struct Machine {
    let folder: TempFolder
    let moves: MoveFolders
    let mover: SessionMover
    let isCodexGone: ProtectedFlag
    private let program: CodexProgram
    private let trash: URL

    var home: URL { folder.url.appending(path: "codex", directoryHint: .isDirectory) }
    var workspace: URL { folder.url.appending(path: "copies/ws-1", directoryHint: .isDirectory) }

    init() throws {
        let folder = try TempFolder()
        self.folder = folder
        let trash = folder.url.appending(path: "trash", directoryHint: .isDirectory)
        self.trash = trash
        let home = folder.url.appending(path: "codex", directoryHint: .isDirectory)
        for made in [trash, home] {
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        }
        moves = MoveFolders(root: folder.url.appending(path: "moves", directoryHint: .isDirectory))
        let program = CodexProgram(
            executable: URL(filePath: #filePath, directoryHint: .notDirectory)
                .appending(path: "../../../../Scripts/fake-codex.sh").standardizedFileURL,
            environment: ProcessInfo.processInfo.environment.merging(["CODEX_HOME": PathKey.plain(home)]) { $1 }
        )
        self.program = program
        let isCodexGone = ProtectedFlag()
        self.isCodexGone = isCodexGone
        let codex = CodexSessionMoving(
            folders: CodexFolders(root: home),
            program: { isCodexGone.withLock { $0 } ? nil : program },
            processes: SystemProcessRunner(),
            log: nil
        )
        mover = SessionMover(
            agents: [(.codex, codex)],
            folders: moves,
            gates: TurnGates<UUID>(),
            platform: DarwinPlatform(
                processes: SystemProcessRunner(),
                trash: { try FileManager.default.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent)) },
                shell: "/bin/sh"
            )
        )
    }

    var trashed: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: trash.path(percentEncoded: false))) ?? []
    }

    static func id(_ name: String) -> String {
        "019b57a8-3c1d-7f02-9c55-" + String(repeating: "0", count: 12 - name.count) + name
    }

    private static func fileName(_ name: String) -> String { "rollout-2026-12-26T09-00-00-\(id(name)).jsonl" }

    func file(_ name: String) -> URL {
        home.appending(path: "sessions/2026/12/26/\(Self.fileName(name))", directoryHint: .notDirectory)
    }

    func bytes(_ name: String) -> Data? { try? Data(contentsOf: file(name)) }
    func exists(_ name: String) -> Bool { bytes(name) != nil }

    func archived(_ name: String) -> Data? {
        try? Data(contentsOf: home.appending(path: "archived_sessions/\(Self.fileName(name))"))
    }

    func putAside(_ name: String) throws {
        let folder = home.appending(path: "archived_sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file(name), to: folder.appending(path: Self.fileName(name)))
    }

    func isPutAside(_ name: String) -> Bool { archived(name) != nil }

    func listed() async throws -> [CodexThread] {
        try await CodexThreads.all(from: CodexShortServer(program: { program }, processes: SystemProcessRunner()))
    }

    /// Adds a line to a conversation, as the stand-in keeps one, after the line the real Codex begins a file with.
    func add(
        _ name: String,
        in cwd: URL? = nil,
        prompt: String = "Prompt",
        name title: String? = nil,
        parent: String? = nil,
        forkOf base: String? = nil
    ) throws {
        let meta: JSONValue = [
            "type": "session_meta",
            "payload": [
                "history_base": base.map { ["thread_id": .string(Self.id($0))] } ?? .null,
                "cwd": .string(PathKey.plain(cwd ?? workspace)),
            ],
        ]
        let thread: JSONValue = [
            "id": .string(Self.id(name)), "cwd": .string(PathKey.plain(cwd ?? workspace)), "preview": .string(prompt),
            "name": title.map(JSONValue.string) ?? .null, "ephemeral": false,
            "parentThreadId": parent.map { .string(Self.id($0)) } ?? .null,
            "forkedFromId": base.map { .string(Self.id($0)) } ?? .null,
            "source": parent == nil ? "cli" : "subAgentThreadSpawn", "gitInfo": .null, "createdAt": 1,
            "updatedAt": 2, "path": .string(PathKey.plain(file(name))), "turns": [],
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let known = bytes(name)
        var text = try known ?? (encoder.encode(meta) + Data("\n".utf8))
        text += try encoder.encode(thread) + Data("\n".utf8)
        try FileManager.default.createDirectory(
            at: file(name).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: file(name))
    }
}
