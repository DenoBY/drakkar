import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Linked workspace")
@MainActor
struct LinkedWorkspaceTests {
    private static let frontRoot = URL(filePath: "/projects/frontend/", directoryHint: .isDirectory)
    private static let frontTree = URL(filePath: "/links/ws-3/frontend/", directoryHint: .isDirectory)

    /// A harness with workspace `ws-3`, linked to a worktree of another project when `linked`.
    private func open(linked: Bool = true) async -> (Harness, ProjectStore) {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        if linked {
            harness.store.links = [
                WorkspaceLink(
                    name: "ws-3",
                    branch: "feature/auth",
                    primary: harness.root,
                    members: [
                        WorkspaceLink.Member(
                            projectRoot: harness.root,
                            worktree: project.workspaces[0].path,
                            base: "main"
                        ),
                        WorkspaceLink.Member(projectRoot: Self.frontRoot, worktree: Self.frontTree, base: "develop"),
                    ]
                )
            ]
        }
        return (harness, project)
    }

    @Test("A workspace is found in its link by path, and gets the other members as linked directories")
    func linkedDirectories() async {
        let (harness, project) = await open()
        let workspace = project.workspaces[0]
        #expect(harness.store.link(of: workspace)?.name == "ws-3")
        #expect(harness.store.linkedDirectories(for: workspace) == [Self.frontTree])
        #expect(harness.store.linkedDirectories(for: project.main).isEmpty)
    }

    @Test("Panes of a linked workspace get the other members' paths")
    func paneEnvironment() async {
        let (harness, project) = await open()
        defer { withExtendedLifetime(harness) {} }
        let shell = project.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        let environment = shell?.command?.environment ?? [:]
        #expect(environment["DRAKKAR_WORKSPACE"] == "ws-3")
        #expect(environment["DRAKKAR_WORKSPACE_INDEX"] == "3")
        #expect(environment["DRAKKAR_LINKED_FRONTEND"] == "/links/ws-3/frontend")
        #expect(environment["DRAKKAR_ADD_DIRS"] == "/links/ws-3/frontend/")
    }

    @Test("claude in a linked workspace starts with the other worktrees added; elsewhere without")
    func claudeLaunch() async {
        let (harness, project) = await open()
        defer { withExtendedLifetime(harness) {} }
        let linked = project.addTab(in: project.workspaces[0].path, kind: .claude, start: .new(sessionID: UUID()))
        let pane = linked.orderedPanes.first
        #expect(await eventually { pane?.command != nil })
        #expect(pane?.command?.command?.contains("--add-dir /links/ws-3/frontend/ --settings") == true)
        #expect(pane?.command?.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == "1")

        let main = project.newTab(.claude).orderedPanes.first
        #expect(await eventually { main?.command != nil })
        #expect(main?.command?.command?.contains("--add-dir") == false)
    }

    @Test("A session starting in a linked pane learns the other repositories; other panes learn nothing")
    func sessionStartContext() async {
        let (harness, project) = await open()
        let linked = project.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        let main = project.newTab(.shell).orderedPanes.first
        let context = await harness.store.sessionStartContext(forAgent: linked?.agentID ?? "", event: .sessionStart)
        #expect(
            context == """
                This is a linked workspace ws-3.
                Also part of this task: /links/ws-3/frontend (repository frontend, branch feature/auth, \
                2 files changed). It is a separate git repository: commit its changes there.
                """
        )
        #expect(await harness.store.sessionStartContext(forAgent: main?.agentID ?? "", event: .sessionStart) == nil)
        #expect(await harness.store.sessionStartContext(forAgent: "unknown", event: .sessionStart) == nil)
    }

    @Test("Sessions that start in a linked workspace are kept with the link, each once")
    func recordsSessions() async {
        let (harness, project) = await open()
        let linked = project.addTab(in: project.workspaces[0].path, kind: .claude, start: .new(sessionID: UUID()))
        let main = project.newTab(.claude)
        for tab in [linked, linked, main] {
            let agentID = tab.orderedPanes.first?.agentID ?? ""
            harness.store.handle(
                HookEvent(name: .sessionStart, sessionID: tab === main ? "other" : "s1", agentID: agentID)
            )
        }
        #expect(harness.store.links.first?.sessions == ["s1"])
    }

    @Test("Without a link a workspace pane gets no linked variables")
    func notLinked() async {
        let (harness, project) = await open(linked: false)
        defer { withExtendedLifetime(harness) {} }
        let shell = project.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        #expect(shell?.command?.environment["DRAKKAR_ADD_DIRS"] == "")
        #expect(shell?.command?.environment.keys.contains { $0.hasPrefix("DRAKKAR_LINKED_") } == false)
    }
}
