import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// A repository with a workspace under a Drakkar root, a Claude copy in the main checkout made from
/// the workspace, and a worktree nobody known made.
struct WorktreeFixture {
    let repo: TempRepository
    let root: URL
    let workspace: URL
    let workspaceHead: String
    let copy: URL
    let external: URL
    let claudeHome: ClaudeHome

    static let lockStart = "Mon Oct 12 18:48:11 2026"

    init() async throws {
        let git = TempRepository.client
        repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("init")
        root = repo.sibling("drakkar-root")
        workspace = root.appending(path: "repo-0000abcd/ws-1", directoryHint: .isDirectory)
        try await git.addWorktree(at: workspace, newBranch: "ws-1", base: "HEAD", in: repo.url)
        try repo.write("b.txt", "b", in: workspace)
        workspaceHead = try await repo.commitAll("work", in: workspace)
        copy = repo.url.appending(path: ".claude/worktrees/agent-a1234567", directoryHint: .isDirectory)
        try await git.addWorktree(at: copy, newBranch: "worktree-agent-a1234567", base: workspaceHead, in: repo.url)
        external = repo.sibling("elsewhere")
        try await git.addWorktree(at: external, newBranch: "other", base: "main", in: repo.url)
        claudeHome = ClaudeHome(root: repo.sibling("claude"))
    }

    func gitdir(of worktree: URL) async throws -> URL {
        try await TempRepository.client.gitPath(".", in: worktree).standardizedFileURL
    }

    func inventory(isAlive: @escaping @Sendable (Int32) -> Bool = { _ in false }) async throws -> Inventory {
        let inventory = DiskWorktreeInventory(
            git: TempRepository.client,
            agents: AgentDefinitions.known.registry,
            probes: [.claude: ClaudeCopyProbe.onThisMac(home: ClaudeFolders(root: claudeHome.root), isAlive: isAlive)],
            home: repo.sibling("home"),
            creationDate: FileCreationDate.of,
            log: DrakkarLog.silent
        )
        return try await inventory.inventory(of: repo.url, inRepositoryFolder: ".worktrees", drakkarRoot: root)
    }

    func lockCopy(pid: Int32, start: String = lockStart) async throws {
        try await repo.git(
            "worktree",
            "lock",
            "--reason",
            "claude agent agent-a1234567 (pid \(pid) start \(start))",
            copy.path(percentEncoded: false)
        )
    }

    func writeSession(pid: Int32, cwd: URL, procStart: String = lockStart) throws {
        let sessions = claudeHome.sessions
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let json = """
            {"pid":\(pid),"sessionId":"s","cwd":"\(cwd.path(percentEncoded: false))","procStart":"\(procStart)"}
            """
        try Data(json.utf8).write(to: sessions.appending(path: "\(pid).json"))
    }
}

func samePath(_ lhs: URL?, _ rhs: URL) -> Bool {
    lhs.map { FilePaths.realPath(of: $0) == FilePaths.realPath(of: rhs) } ?? false
}

extension Inventory {
    func entry(_ path: URL) -> ClassifiedWorktree? {
        entries.first { samePath($0.worktree.path, path) }
    }
}

@Suite("Worktree inventory", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreeInventoryTests {
    @Test("Classifies main, a Drakkar workspace, a Claude copy and an external worktree")
    func classifies() async throws {
        let fixture = try await WorktreeFixture()
        try Data(fixture.workspaceHead.utf8)
            .write(to: try await fixture.gitdir(of: fixture.copy).appending(path: "CLAUDE_BASE"))
        let inventory = try await fixture.inventory()

        #expect(inventory.entries.count == 4)
        #expect(inventory.entry(fixture.repo.url)?.kind == .main)
        #expect(inventory.entry(fixture.workspace)?.kind == .workspace)
        #expect(inventory.entry(fixture.external)?.kind == .external)
        let copy = try #require(inventory.entry(fixture.copy))
        #expect(
            copy.kind
                == .agent(
                    AgentWorktreeOwner(agent: "claude", displayName: "Claude", isDisposable: true, locksCopies: true)
                )
        )
        #expect(samePath(copy.parent, fixture.workspace))

        let main = try #require(inventory.entries.first)
        #expect(inventory.nestedByCopy == [main.worktree.path: [".claude/worktrees/agent-a1234567"]])
        #expect(inventory.gitdirs.count == 3)
        #expect(samePath(inventory.gitdirs[copy.worktree.path], try await fixture.gitdir(of: fixture.copy)))
    }

    @Test("A Claude copy without evidence stays under the main checkout")
    func copyWithoutEvidence() async throws {
        let fixture = try await WorktreeFixture()
        let inventory = try await fixture.inventory()
        #expect(samePath(inventory.entry(fixture.copy)?.parent, fixture.repo.url))
    }

    @Test("A base that is also the main checkout's HEAD names no workspace")
    func ambiguousBase() async throws {
        let fixture = try await WorktreeFixture()
        let mainHead = try await fixture.repo.git("rev-parse", "HEAD")
        try Data(mainHead.utf8).write(to: try await fixture.gitdir(of: fixture.copy).appending(path: "CLAUDE_BASE"))
        let inventory = try await fixture.inventory()
        #expect(samePath(inventory.entry(fixture.copy)?.parent, fixture.repo.url))
    }

    @Test("The live Claude session's directory names the parent, remembered after Claude exits")
    func learnsParentFromSession() async throws {
        let fixture = try await WorktreeFixture()
        try await fixture.lockCopy(pid: 4242)
        try fixture.writeSession(pid: 4242, cwd: fixture.workspace.appending(path: "sub"))

        let live = try await fixture.inventory { $0 == 4242 }
        #expect(samePath(live.entry(fixture.copy)?.parent, fixture.workspace))
        let learned = try await fixture.gitdir(of: fixture.copy).appending(path: "drakkar-parent.json")
        #expect(FileManager.default.fileExists(atPath: learned.path(percentEncoded: false)))

        try FileManager.default.removeItem(at: fixture.claudeHome.sessions)
        let later = try await fixture.inventory()
        #expect(samePath(later.entry(fixture.copy)?.parent, fixture.workspace))
    }

    @Test("A session file of a reused pid is not trusted")
    func reusedPID() async throws {
        let fixture = try await WorktreeFixture()
        try await fixture.lockCopy(pid: 4242)
        try fixture.writeSession(pid: 4242, cwd: fixture.workspace, procStart: "Tue Oct 13 09:00:00 2026")
        let inventory = try await fixture.inventory { $0 == 4242 }
        #expect(samePath(inventory.entry(fixture.copy)?.parent, fixture.repo.url))
    }

    @Test("Reads gitdir agent markers and Drakkar's marker")
    func readsMarkers() async throws {
        let fixture = try await WorktreeFixture()
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: fixture.repo.url.path(percentEncoded: false),
            name: "ws-1",
            branch: "ws-1",
            base: "main"
        )
        try await WorktreeMarkerStore(git: TempRepository.client).write(marker, in: fixture.external)
        let inventory = try await fixture.inventory()
        #expect(inventory.entry(fixture.external)?.kind == .workspace)
        #expect(inventory.entry(fixture.external)?.marker == marker)
    }
}
