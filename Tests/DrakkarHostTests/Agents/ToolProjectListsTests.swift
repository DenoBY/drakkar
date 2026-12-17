import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Whether the engine's list of a project places the folder of an agent that calls a workspace tool, or the list is
/// read again first.
@Suite("Where the list of a project places a caller's folder")
struct ToolProjectListsTests {
    private let root = URL(filePath: "/projects/shop", directoryHint: .isDirectory)

    private func project(layout: WorktreeLayout?) -> ToolProject {
        ToolProject(
            root: root,
            name: "shop",
            layout: layout,
            listed: nil,
            main: ToolWorkspace(name: "main", path: root, isMain: true),
            workspaces: [],
            nested: [],
            rootIsRepository: true,
            others: []
        )
    }

    private func folder(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    @Test("A folder inside the main checkout is listed; one where workspaces are made, or outside, is not")
    func insideTheMainCheckout() {
        let inRepository = project(
            layout: WorktreeLayout(root: nil, repoKey: "shop-1a2b", inRepositoryFolder: ".worktrees")
        )
        #expect(inRepository.lists(root))
        #expect(inRepository.lists(folder("/projects/shop/src/app")))
        #expect(inRepository.lists(folder("/projects/shop/.worktreesX")))
        #expect(!inRepository.lists(folder("/projects/shop/.worktrees/ws-1")))
        #expect(!inRepository.lists(folder("/projects/elsewhere")))

        let located = project(
            layout: WorktreeLayout(
                root: folder("/projects/shop/wt"),
                repoKey: "shop-1a2b",
                inRepositoryFolder: ".worktrees"
            )
        )
        #expect(located.lists(folder("/projects/shop/src")))
        #expect(located.lists(folder("/projects/shop/wt")))
        #expect(!located.lists(folder("/projects/shop/wt/shop-1a2b/ws-1")))
        #expect(!located.lists(folder("/projects/shop/.worktrees/old")))

        let outside = project(
            layout: WorktreeLayout(
                root: folder("/home/.drakkar"),
                repoKey: "shop-1a2b",
                inRepositoryFolder: ".worktrees"
            )
        )
        #expect(outside.lists(folder("/projects/shop/src")))
    }

    @Test("Without the layout only the main checkout itself is listed")
    func withoutLayout() {
        let unknown = project(layout: nil)
        #expect(unknown.lists(root))
        #expect(!unknown.lists(folder("/projects/shop/src")))
    }

    @Test("A row the window shows where workspaces are made, and the list lacks, is missed; one elsewhere is not")
    func rowsOfTheWindow() {
        let located = project(
            layout: WorktreeLayout(
                root: folder("/home/.drakkar"),
                repoKey: "shop-1a2b",
                inRepositoryFolder: ".worktrees"
            )
        )
        #expect(located.misses([root, folder("/home/.drakkar/shop-1a2b/ws-1")]))
        #expect(located.misses([folder("/projects/shop/.worktrees/old")]))
        #expect(!located.misses([root, folder("/projects/shop/src"), folder("/home/.drakkar/api-3c4d/ws-1")]))
        #expect(!project(layout: nil).misses([folder("/home/.drakkar/shop-1a2b/ws-1")]))
    }

    @Test("A workspace git lists before its marker is read again: its agent learns its parent at once")
    func workspaceListedBeforeItsMarker() async throws {
        let server = try await ToolServer()
        let repository = server.repository
        let layout = try #require(await server.engine.lists.layout(of: repository))
        let parent = try await HostWorkspaceMaker(client: server.client).create(
            WorkspaceOptions(base: "main", branch: "feature/login"),
            in: repository,
            layout: layout,
            preferences: ProjectPreferences(root: repository),
            events: { _ in }
        ).workspace
        let child = layout.workspacesFolder(project: repository).appending(path: "ws-9", directoryHint: .isDirectory)
        _ = try await server.client.call(
            .agentPlace,
            AgentPlacement(
                agentID: "child",
                workspace: AgentWorkspace(
                    project: repository.path(percentEncoded: false),
                    folder: child.path(percentEncoded: false)
                )
            )
        )
        _ = try await server.engine.lists.list(repository, origin: "window")
        // A maker that does not tell the engine: the watches read git's worktree before its marker is written.
        _ = try await TempRepository.git(
            ["worktree", "add", "-q", "-b", "feature/form", child.path(percentEncoded: false)],
            in: repository
        )
        #expect(
            await eventually {
                await server.engine.lists.current(of: repository)?.entries.contains {
                    $0.worktree.path.lastPathComponent == "ws-9" && $0.marker == nil
                } == true
            }
        )
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: repository.path(percentEncoded: false),
            name: "ws-9",
            branch: "feature/form",
            base: "main",
            parent: parent.path.path(percentEncoded: false),
            parentBranch: "feature/login",
            createdBy: .agent
        )
        let gitdir = repository.appending(path: ".git/worktrees/ws-9", directoryHint: .isDirectory)
        try marker.encoded().write(to: gitdir.appending(path: DrakkarWorktreeMarker.fileName))

        let info = await server.call(DrakkarMCPTools.workspaceInfo, as: "child")
        #expect(!info.isError && info.text.contains(#""parent":"login""#), "\(info.text)")
        await server.finish()
    }
}
