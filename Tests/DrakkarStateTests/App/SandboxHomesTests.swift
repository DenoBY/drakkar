import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Sandbox homes of the harnesses")
struct SandboxHomesTests {
    @Test("The default ~/ Location and Claude Code's folder lie inside the root")
    func homesInsideRoot() async throws {
        let root = URL(filePath: "/sandbox/\(UUID().uuidString)/", directoryHint: .isDirectory)
        let homes = SandboxHomes(root: root)
        let project = root.appending(path: "drakkar", directoryHint: .isDirectory)
        let disk = DiskWorkspaceMaker(
            platform: DarwinPlatform(processes: SystemProcessRunner(environment: TestEnvironment.inherited)),
            agents: AgentDefinitions.known.registry
        )
        let manager = homes.worktrees(
            git: FakeGit(root: project),
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            maker: LayoutMaker(),
            scripts: disk,
            remover: disk
        )

        let layout = try await manager.layout(for: project, settings: Settings())

        let workspaces = try #require(layout.root).path(percentEncoded: false)
        #expect(workspaces.hasPrefix(root.path(percentEncoded: false)))
        #expect(homes.claude.root.path(percentEncoded: false).hasPrefix(root.path(percentEncoded: false)))
    }
}

/// Lays workspaces out where the Location says, as a host would for a repository whose common dir is its `.git`;
/// makes none.
private struct LayoutMaker: WorkspaceMaker {
    struct Unsupported: Error {}

    func layout(for project: URL, root: URL?, inRepositoryFolder: String, isRepository: Bool) async throws
        -> WorktreeLayout
    {
        WorktreeLayout(
            root: root,
            inRepositoryFolder: inRepositoryFolder,
            repoName: project.lastPathComponent,
            commonDir: project.appending(path: ".git", directoryHint: .isDirectory)
        )
    }

    func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        throw Unsupported()
    }

    func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        throw Unsupported()
    }

    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> PreparedWorkspace {
        throw Unsupported()
    }

    func createGroup(
        _ options: GroupWorkspaceOptions,
        events: @escaping @Sendable (GroupCreationEvent) -> Void
    ) async throws(GroupCreationError) -> PreparedGroup {
        throw GroupCreationError(project: options.root, error: .needsWorkspaceRoot)
    }

    func addGroupProject(_ project: GroupProjectOptions, to group: WorkspaceGroup, place: Int) async throws
        -> PreparedWorkspace
    {
        throw Unsupported()
    }

    func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] { [:] }

    func changeMarker(of worktree: URL, _ change: MarkerChange) async throws { throw Unsupported() }

    func refusedRootCopies(of root: URL, projects: [URL], copy: [String], sync: [String], removedPresets: [String])
        async -> [String]
    { [] }

    func provideRootFiles(_ root: URL, into folder: URL, leaving: [URL], preferences: ProjectPreferences) async
        -> [FailedCopy]
    { [] }

    func linkRootFiles(_ root: URL, into folder: URL, leaving: [URL], preferences: ProjectPreferences) async throws
        -> [FailedCopy]
    { [] }
}
