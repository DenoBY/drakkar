import DrakkarCore
import Foundation
import Testing

@Suite("Workspace link")
struct WorkspaceLinkTests {
    private static let back = URL(filePath: "/Users/dev/Projects/backend/", directoryHint: .isDirectory)
    private static let front = URL(filePath: "/Users/dev/Projects/frontend/", directoryHint: .isDirectory)
    private static let links = URL(filePath: "/Users/dev/.drakkar/worktrees/links/ws-3/", directoryHint: .isDirectory)
    private static let backTree = links.appending(path: "backend/", directoryHint: .isDirectory)
    private static let frontTree = links.appending(path: "frontend/", directoryHint: .isDirectory)

    private static let link = WorkspaceLink(
        name: "ws-3",
        branch: "feature/auth",
        primary: back,
        members: [
            WorkspaceLink.Member(projectRoot: back, worktree: backTree, base: "main"),
            WorkspaceLink.Member(projectRoot: front, worktree: frontTree, base: "develop"),
        ]
    )

    @Test("A member is found by its worktree, with or without the trailing slash")
    func memberLookup() {
        #expect(
            Self.link.member(at: URL(filePath: "/Users/dev/.drakkar/worktrees/links/ws-3/frontend"))?.base == "develop"
        )
        #expect(Self.link.member(at: Self.back) == nil)
        #expect(Self.link.others(than: Self.backTree).map(\.worktree) == [Self.frontTree])
    }

    @Test("Every member listed by its repository is linked")
    func linked() {
        let state = Self.link.state(worktrees: [
            Self.back: [
                Worktree(path: Self.back, head: "a", branch: "main"),
                Worktree(path: Self.backTree, head: "b", branch: "x"),
            ],
            URL(filePath: "/Users/dev/Projects/frontend"): [
                Worktree(path: Self.frontTree, head: "c", branch: "feature/auth")
            ],
        ])
        #expect(state == .linked)
    }

    @Test("A member that git no longer lists, lists as prunable, or whose project has no list is missing")
    func unlinked() {
        let pruned = Worktree(
            path: Self.frontTree,
            head: "c",
            branch: "feature/auth",
            prunableReason: "gitdir file points to non-existent location"
        )
        #expect(
            Self.link.state(worktrees: [
                Self.back: [Worktree(path: Self.backTree, head: "b", branch: nil)], Self.front: [pruned],
            ]) == .unlinked(missing: [Self.frontTree])
        )
        #expect(Self.link.state(worktrees: [:]) == .unlinked(missing: [Self.backTree, Self.frontTree]))
    }

    @Test("The session context names every other member, its repository, branch and changed files when counted")
    func sessionContext() {
        #expect(
            Self.link.sessionContext(at: Self.backTree, changedFiles: [Self.frontTree: 1])
                == """
                This is a linked workspace ws-3.
                Also part of this task: /Users/dev/.drakkar/worktrees/links/ws-3/frontend (repository frontend, \
                branch feature/auth, 1 file changed). It is a separate git repository: commit its changes there.
                """
        )
        let uncounted = Self.link.sessionContext(at: Self.frontTree, changedFiles: [:])
        #expect(uncounted?.contains("(repository backend, branch feature/auth).") == true)
        var alone = Self.link
        alone.members.removeLast()
        #expect(alone.sessionContext(at: Self.backTree, changedFiles: [:]) == nil)
    }

    @Test("A pane in a member gets the link's name and number and the other members' paths")
    func environment() {
        #expect(
            Self.link.environment(at: Self.backTree) == [
                "DRAKKAR_WORKSPACE": "ws-3",
                "DRAKKAR_WORKSPACE_KEY": "ws_3",
                "DRAKKAR_WORKSPACE_INDEX": "3",
                "DRAKKAR_LINKED_FRONTEND": "/Users/dev/.drakkar/worktrees/links/ws-3/frontend",
            ]
        )
    }
}

@Suite("Workspace variables")
struct WorkspaceVariablesTests {
    private static func member(_ project: String, _ worktree: String) -> WorkspaceLink.Member {
        WorkspaceLink.Member(projectRoot: URL(filePath: project), worktree: URL(filePath: worktree), base: "main")
    }

    @Test("A ws-N workspace gets its name and number, any other name only its name")
    func plain() {
        #expect(
            WorkspaceEnvironment.variables(for: URL(filePath: "/p/.worktrees/ws-12/"))
                == [
                    "DRAKKAR_WORKSPACE": "ws-12", "DRAKKAR_WORKSPACE_KEY": "ws_12", "DRAKKAR_WORKSPACE_INDEX": "12",
                ]
        )
        #expect(
            WorkspaceEnvironment.variables(for: URL(filePath: "/p/.worktrees/fix-login")) == [
                "DRAKKAR_WORKSPACE": "fix-login", "DRAKKAR_WORKSPACE_KEY": "fix_login",
            ]
        )
        #expect(
            WorkspaceEnvironment.variables(name: "ws-x", linked: []) == [
                "DRAKKAR_WORKSPACE": "ws-x", "DRAKKAR_WORKSPACE_KEY": "ws_x",
            ]
        )
    }

    @Test("Linked names are upper-cased, with other characters as _, and repeated names numbered")
    func linkedNames() {
        let variables = WorkspaceEnvironment.variables(
            name: "ws-1",
            linked: [
                Self.member("/a/web-app", "/l/ws-1/web-app"),
                Self.member("/b/web-app/", "/l/ws-1/web-app-2/"),
                Self.member("/c/my app.v2", "/l/ws-1/app"),
                Self.member("/e/日本", "/l/ws-1/jp"),
                Self.member("/d/web-app", "/l/ws-1/web-app-3"),
            ]
        )
        #expect(variables["DRAKKAR_LINKED_WEB_APP"] == "/l/ws-1/web-app")
        #expect(variables["DRAKKAR_LINKED_WEB_APP_2"] == "/l/ws-1/web-app-2")
        #expect(variables["DRAKKAR_LINKED_WEB_APP_3"] == "/l/ws-1/web-app-3")
        #expect(variables["DRAKKAR_LINKED_MY_APP_V2"] == "/l/ws-1/app")
        #expect(variables["DRAKKAR_LINKED___"] == "/l/ws-1/jp")
        #expect(variables.count == 8)
    }
}
