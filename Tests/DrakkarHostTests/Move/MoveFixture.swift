import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

/// One machine of a move in a test: its host behind a connected client, and its Claude Code's folder.
struct MoveSide: Sendable {
    let host: any HostUnderTest
    let client: HostClient
    let claude: URL
    /// True for a server's host, which keeps a workspace's sessions in a folder named after its id.
    let keepsSessionsByID: Bool
    /// Cuts the client's connection where a test says, as a link that drops in the middle of a move.
    let cut = TransportCut()

    var disk: any TestDisk { host.disk }

    /// Connects a client of the host's build.
    static func connect(_ host: any HostUnderTest, claude: URL, keepsSessionsByID: Bool) async throws -> MoveSide {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "move-tests", name: "Move tests"),
                requiresExactBuild: true
            ),
            configuration: .linuxTests
        )
        let side = MoveSide(host: host, client: client, claude: claude, keepsSessionsByID: keepsSessionsByID)
        try await client.connect(over: CuttableTransport(try await host.connect(), cut: side.cut))
        return side
    }

    /// Connects the client again over a new connection, as after a drop.
    func reconnect() async throws {
        await client.disconnect()
        try await client.connect(over: CuttableTransport(try await host.connect(), cut: cut))
    }

    /// Runs git in `folder` on the machine.
    @discardableResult
    func git(_ arguments: [String], in folder: URL) async throws -> String {
        let result = try await disk.run(["git"] + arguments, in: folder)
        guard result.status == 0 else {
            throw FixtureError(description: "git \(arguments.joined(separator: " ")) failed: \(result.errors)")
        }
        return result.output
    }

    /// Runs a shell line in `folder` on the machine.
    @discardableResult
    func shell(_ line: String, in folder: URL) async throws -> String {
        let result = try await disk.run(["sh", "-c", line], in: folder)
        guard result.status == 0 else { throw FixtureError(description: "\(line) failed: \(result.errors)") }
        return result.output
    }

    /// The folder Claude Code keeps the sessions of the workspace at `workspace` with id `id` in on the machine.
    func sessionsFolder(of workspace: URL, id: UUID) -> URL {
        guard !keepsSessionsByID else {
            return claude.appending(path: "projects/\(ProjectFolderName.workspace(id))", directoryHint: .isDirectory)
        }
        // Claude Code names it after the real path of its folder, `/private/var` where the path says `/var`; a
        // host in this process runs on this machine's disk.
        let parent = workspace.deletingLastPathComponent().path(percentEncoded: false)
        let path = PathKey.joined(PathKey.realIfPresent(parent) ?? parent, workspace.lastPathComponent)
        return claude.appending(path: "projects/\(ProjectFolderName.encode(path))", directoryHint: .isDirectory)
    }
}

/// Where a ``CuttableTransport`` cuts its connection: after so many more bytes sent, once a test arms it.
final class TransportCut: Sendable {
    private let left = Mutex<Int?>(nil)
    private let renamed = Mutex<(from: [UInt8], to: [UInt8])?>(nil)

    /// Sends calls of `method` as calls of `unknown`, a name of the same length the host does not know, so the host
    /// refuses them.
    func refuse(_ method: String, asIfCalled unknown: String) {
        precondition(method.utf8.count == unknown.utf8.count, "a frame keeps its length")
        renamed.withLock { $0 = (Array("\"\(method)\"".utf8), Array("\"\(unknown)\"".utf8)) }
    }

    /// `bytes` with the refused method renamed.
    func rewritten(_ bytes: [UInt8]) -> [UInt8] {
        guard let (from, to) = renamed.withLock({ $0 }) else { return bytes }
        return Array(bytes.replacing(from, with: to))
    }

    /// Cuts the connection once it has sent `bytes` more: the bytes before go through whole, as on a link that drops.
    func arm(after bytes: Int) {
        left.withLock { $0 = bytes }
    }

    /// Whether a send of `count` bytes goes through; the first that does not disarms the cut.
    func passes(_ count: Int) -> Bool {
        left.withLock { left in
            guard let rest = left else { return true }
            guard count > rest else {
                left = rest - count
                return true
            }
            left = nil
            return false
        }
    }
}

/// A transport that closes itself where its ``TransportCut`` says, at once and whatever the run's load: a drop at a
/// moment a test chooses, not one a task may bring too late.
final class CuttableTransport: HostTransport {
    private let inner: any HostTransport
    private let cut: TransportCut

    init(_ inner: any HostTransport, cut: TransportCut) {
        self.inner = inner
        self.cut = cut
    }

    var incoming: AsyncStream<[UInt8]> { inner.incoming }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        guard cut.passes(bytes.count) else {
            await inner.close()
            throw TransportClosed()
        }
        try await inner.send(cut.rewritten(bytes))
    }

    func close() async {
        await inner.close()
    }
}

/// A workspace that holds every kind of work a move carries: a commit of its own, a change in the index and another
/// of the same file in the working copy, a removed file, a file whose mode changed, new files, a link, a file
/// larger than the chunks a move sends, a `.env` the Copy list names, and a session with a subagent.
///
/// The file is small: a test build hashes it in unoptimized Swift, about 3 MB a second, several times a move, and
/// one of a few megabytes took a move test past its hang guard in a loaded run. One test moves a file larger than a
/// piece the move reads.
final class MoveWorkspace: Sendable {
    let side: MoveSide
    let root: URL
    let project: URL
    let layout: WorktreeLayout
    let workspace: URL
    let id: UUID
    init(side: MoveSide, root: URL, project: URL, layout: WorktreeLayout, workspace: URL, id: UUID) {
        self.side = side
        self.root = root
        self.project = project
        self.layout = layout
        self.workspace = workspace
        self.id = id
    }

    deinit {
        if side.disk is LocalDisk { try? FileManager.default.removeItem(at: root) }
    }

    static let session = "5e551011-0000-4000-8000-000000000001"
    static let copy = [".env"]
    /// The files whose bytes must come along, as they are in the workspace.
    static let files = [
        "src/app.txt", "feature.txt", "tool.sh", "notes/todo.md", "big.bin", ".env", "README.md",
    ]

    /// Makes a project with one workspace on the machine of `side`.
    static func make(on side: MoveSide, bigBytes: Int = 300_000) async throws -> MoveWorkspace {
        let root = try await side.disk.makeFolder(named: "drakkar-move")
        let project = root.appending(path: "project", directoryHint: .isDirectory)
        try await side.disk.makeFolders(project)
        try await side.git(["init", "-q", "-b", "main"], in: project)
        try await side.disk.write([
            (project.appending(path: ".gitignore"), Data(".env\n".utf8)),
            (project.appending(path: "README.md"), Data("hello\n".utf8)),
            (project.appending(path: "src/app.txt"), Data("one\ntwo\n".utf8)),
            (project.appending(path: "tool.sh"), Data("echo tool\n".utf8)),
            (project.appending(path: "gone.txt"), Data("bye\n".utf8)),
        ])
        try await side.disk.makeExecutable(project.appending(path: "tool.sh"))
        try await side.git(["add", "-A"], in: project)
        try await side.git(["commit", "-q", "-m", "Base"], in: project)
        let maker = HostWorkspaceMaker(client: side.client)
        let layout = try await maker.layout(
            for: project,
            root: root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: project,
            layout: layout,
            preferences: ProjectPreferences(root: project),
            events: { _ in }
        )
        let workspace = made.workspace.path
        try await side.disk.write("feature\n", to: workspace.appending(path: "feature.txt"))
        try await side.git(["add", "feature.txt"], in: workspace)
        try await side.git(["commit", "-q", "-m", "Feature"], in: workspace)
        try await side.disk.write("one\ntwo\nthree\n", to: workspace.appending(path: "src/app.txt"))
        try await side.git(["add", "src/app.txt"], in: workspace)
        try await side.disk.write([
            (workspace.appending(path: "src/app.txt"), Data("one\nTWO\nthree\n".utf8)),
            (workspace.appending(path: "notes/todo.md"), Data("- move it\n".utf8)),
            (workspace.appending(path: ".env"), Data("SECRET=1\n".utf8)),
        ])
        try await side.shell(
            "rm gone.txt && chmod 644 tool.sh && ln -s src/app.txt link && "
                + "head -c \(bigBytes) /dev/urandom > big.bin",
            in: workspace
        )
        let marker = try await side.git(["rev-parse", "--git-path", DrakkarWorktreeMarker.fileName], in: workspace)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let markerFile = marker.hasPrefix("/") ? URL(filePath: marker) : workspace.appending(path: marker)
        let id = try #require(DrakkarWorktreeMarker.decode(try await side.disk.read(markerFile))).id
        let moving = MoveWorkspace(
            side: side,
            root: root,
            project: project,
            layout: layout,
            workspace: workspace,
            id: id
        )
        try await moving.writeSession()
        return moving
    }

    /// Writes the session that ran in the workspace, with a subagent's transcript in its folder.
    func writeSession() async throws {
        let folder = side.sessionsFolder(of: workspace, id: id)
        let cwd = workspace.path(percentEncoded: false)
        try await side.disk.write([
            (folder.appending(path: "\(Self.session).jsonl"), Data(Self.transcript(cwd: cwd).utf8)),
            (folder.appending(path: "\(Self.session)/subagents/agent-1.jsonl"), Data("{\"type\":\"user\"}\n".utf8)),
        ])
    }

    static func transcript(cwd: String) -> String {
        #"{"type":"user","uuid":"u1","timestamp":"2026-11-09T10:00:00.000Z","cwd":"\#(cwd)","sessionId":"\#(session)","#
            + #""message":{"role":"user","content":"Move me"}}"# + "\n"
    }

    /// Makes the project's place on the machine of `target`: a clone of the branch `main` here, as Add to does with a
    /// bundle.
    func place(on target: MoveSide, in folder: URL? = nil) async throws -> MovePlace {
        let bundle = root.appending(path: "main.bundle")
        try await side.git(["bundle", "create", "-q", bundle.path(percentEncoded: false), "main"], in: project)
        let bytes = try await side.disk.read(bundle)
        var targetRoot = try await target.disk.makeFolder(named: "drakkar-move-place")
        if let folder {
            try await target.disk.remove(targetRoot)
            targetRoot = folder
            try await target.disk.makeFolders(folder)
        }
        let copied = targetRoot.appending(path: "main.bundle")
        try await target.disk.write([(copied, bytes)])
        try await target.git(
            ["clone", "-q", "-b", "main", copied.path(percentEncoded: false), "project"],
            in: targetRoot
        )
        let targetProject = targetRoot.appending(path: "project", directoryHint: .isDirectory)
        let layout = try await HostWorkspaceMaker(client: target.client).layout(
            for: targetProject,
            root: targetRoot.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        return MovePlace(disk: target.disk, root: targetRoot, project: targetProject, layout: layout)
    }
}

/// A project's place on the machine a workspace moves to, its folder removed with the value on this machine.
final class MovePlace: Sendable {
    let disk: (any TestDisk)?
    let root: URL?
    let project: URL
    let layout: WorktreeLayout

    init(disk: (any TestDisk)? = nil, root: URL? = nil, project: URL, layout: WorktreeLayout) {
        self.disk = disk
        self.root = root
        self.project = project
        self.layout = layout
    }

    deinit {
        if disk is LocalDisk, let root { try? FileManager.default.removeItem(at: root) }
    }
}

extension TestDisk {
    /// The text of the file at `file`.
    func text(of file: URL) async throws -> String {
        try #require(String(bytes: try await read(file), encoding: .utf8))
    }
}

/// What a workspace holds, as a test compares it after a move.
struct MovedState: Equatable, CustomStringConvertible {
    var status: String
    var head: String
    var branch: String
    var files: [String: Data]
    var executable: Bool
    var link: String

    var description: String { "\(branch)@\(head)\n\(status)\nfiles: \(files.keys.sorted())" }

    /// Reads the workspace at `workspace` on the machine of `side`.
    static func read(_ workspace: URL, on side: MoveSide) async throws -> MovedState {
        var files: [String: Data] = [:]
        for path in MoveWorkspace.files {
            files[path] = try await side.disk.read(workspace.appending(path: path))
        }
        return MovedState(
            status: try await side.git(
                ["status", "--porcelain=v2", "--untracked-files=all", "--no-renames"],
                in: workspace
            ),
            head: try await side.git(["rev-parse", "HEAD"], in: workspace),
            branch: try await side.git(["symbolic-ref", "--short", "HEAD"], in: workspace),
            files: files,
            executable: (try await side.disk.run(["test", "-x", "tool.sh"], in: workspace)).status == 0,
            link: try await side.shell("readlink link", in: workspace)
        )
    }
}

/// A Claude Code of a machine whose version, sign-in and updates a test sets.
final class FakeClaude: MoveAgent {
    struct State {
        var current: ClaudeVersion?
        var signedIn = true
        var failure: ClaudeSetupFailure?
        var updates: [ClaudeVersion] = []
    }

    let state: Mutex<State>

    init(_ current: String?, signedIn: Bool = true, failure: ClaudeSetupFailure? = nil) {
        state = Mutex(State(current: current.flatMap(ClaudeVersion.init), signedIn: signedIn, failure: failure))
    }

    var updates: [ClaudeVersion] { state.withLock { $0.updates } }

    func version() async throws(HostError) -> ClaudeVersion? { state.withLock { $0.current } }

    func isSignedIn() async throws(HostError) -> Bool { state.withLock { $0.signedIn } }

    func update(to version: ClaudeVersion) async throws(MoveUpdateFailure) {
        let failure = state.withLock { state in
            state.updates.append(version)
            if state.failure == nil { state.current = version }
            return state.failure
        }
        if let failure { throw MoveUpdateFailure(failure) }
    }
}

/// ``TestProcesses`` that runs a test's step right before the first program whose arguments end with the ones it
/// was given: what happens on the machine in the middle of a host's action.
final class CommandHooks: ProcessRunner {
    private let inner = TestProcesses()
    private let hook = Mutex<(arguments: [String], step: @Sendable () -> Void)?>(nil)
    private let ran = Mutex(false)

    /// Runs `step` once, before the first program run with arguments that end with `arguments`.
    func before(_ arguments: [String], _ step: @escaping @Sendable () -> Void) {
        hook.withLock { $0 = (arguments, step) }
    }

    /// True once the step ran.
    var fired: Bool { ran.withLock { $0 } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        fire(for: request)
        return try await inner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        fire(for: request)
        return inner.stream(request)
    }

    private func fire(for request: ProcessRequest) {
        let step = hook.withLock { hook -> (@Sendable () -> Void)? in
            // A folder's path is the same with or without its last slash.
            let trimmed = { (argument: String) in argument.hasSuffix("/") ? String(argument.dropLast()) : argument }
            guard let armed = hook,
                request.arguments.suffix(armed.arguments.count).map(trimmed) == armed.arguments.map(trimmed)
            else { return nil }
            hook = nil
            return armed.step
        }
        guard let step else { return }
        step()
        ran.withLock { $0 = true }
    }
}
