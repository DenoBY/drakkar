import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// Where an agent may edit, worked out from what the host knows of its project.
@Suite("Edit scopes from the host's lists")
struct EditScopeFactsTests {
    private static let base = URL(filePath: "/drakkar-edit-scopes", directoryHint: .isDirectory)
    private static let repo = folder("repo")
    private static let layout = WorktreeLayout(root: folder("location"), repoKey: "repo")

    private static func folder(_ path: String) -> URL {
        base.appending(path: path, directoryHint: .isDirectory)
    }

    private static func keys(_ urls: [URL]) -> Set<String> {
        Set(urls.map(EditScopeFacts.key))
    }

    private static func entry(
        _ path: URL,
        _ kind: WorktreeKind,
        branch: String? = nil,
        parent: URL? = nil,
        marker: DrakkarWorktreeMarker? = nil
    ) -> ClassifiedWorktree {
        ClassifiedWorktree(
            worktree: Worktree(path: path, head: "abc", branch: branch),
            kind: kind,
            parent: parent,
            marker: marker
        )
    }

    private static func marker(name: String, root: URL? = nil, groupID: UUID? = nil) -> DrakkarWorktreeMarker {
        DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: repo.path(percentEncoded: false),
            name: name,
            branch: name,
            base: "main",
            root: root.map { $0.path(percentEncoded: false) },
            groupID: groupID
        )
    }

    private static let claude = WorktreeKind.agent(AgentWorktreeOwner(agent: "claude", displayName: "Claude"))

    /// A repository with workspaces `ws-3` and `ws-4`.
    private static func repository(_ extra: [ClassifiedWorktree] = []) -> EditScopeFacts {
        EditScopeFacts(
            project: repo,
            layout: layout,
            listed: Inventory(
                entries: [
                    entry(repo, .main, branch: "main"),
                    entry(folder("location/repo/ws-3"), .workspace, branch: "ws-3"),
                    entry(folder("location/repo/ws-4"), .workspace, branch: "feature/login-form"),
                ] + extra
            )
        )
    }

    @Test("A workspace's agent may edit its folder and its subagents' copies; the main checkout's is not limited")
    func workspace() throws {
        let facts = Self.repository()
        let workspace = Self.folder("location/repo/ws-3")
        let scope = try #require(facts.scope(ofFolder: workspace))
        #expect(scope.name == "ws-3")
        #expect(scope.folders == [workspace])
        #expect(
            scope.extraFolders == [
                WorktreeLocation.agentsPath(root: Self.folder("location"), key: "repo", workspace: "ws-3")
            ]
        )
        #expect(Self.keys(scope.readOnly) == Self.keys([Self.repo, Self.folder("location/repo/ws-4")]))
        #expect(facts.scope(ofFolder: Self.repo) == nil)
    }

    @Test("A workspace goes by the name the user gave it, else its branch without the type, else its folder")
    func names() throws {
        var facts = Self.repository()
        let named = Self.folder("location/repo/ws-4")
        #expect(facts.scope(ofFolder: named)?.name == "login-form")
        facts.names = [EditScopeFacts.key(named): "Login form"]
        #expect(facts.scope(ofFolder: named)?.name == "Login form")
        // A folder the list does not have, such as a gone workspace's that a tab keeps, goes by its folder.
        let gone = Self.folder("location/repo/ws-9")
        let scope = try #require(facts.scope(ofFolder: gone))
        #expect(scope.name == "ws-9")
        #expect(scope.folders == [gone])
        #expect(scope.extraFolders.isEmpty)
        #expect(Self.keys(scope.readOnly).contains(EditScopeFacts.key(Self.repo)))
    }

    @Test("A claude in a tab of an agent's copy edits that copy, its workspace and their copies")
    func copyTab() throws {
        let workspace = Self.folder("location/repo/ws-3")
        let copy = Self.folder("location/repo/agents/ws-3/agent-a33")
        let sibling = Self.folder("location/repo/agents/ws-3/agent-a34")
        let facts = Self.repository([
            Self.entry(copy, Self.claude, marker: Self.marker(name: "agent-a33", root: workspace)),
            Self.entry(sibling, Self.claude, parent: workspace),
        ])
        let scope = try #require(facts.scope(ofFolder: copy))
        #expect(Self.keys(scope.folders) == Self.keys([copy, workspace]))
        let agents = WorktreeLocation.agentsPath(root: Self.folder("location"), key: "repo", workspace: "ws-3")
        #expect(Self.keys(scope.extraFolders) == Self.keys([agents, sibling]))
        #expect(scope.name == "ws-3")
        #expect(Self.keys(scope.readOnly).contains(EditScopeFacts.key(Self.repo)))

        // A copy of the main checkout's agent edits it and the main checkout.
        let mainCopy = Self.folder("repo/.claude/worktrees/agent-a35")
        let main = Self.repository([Self.entry(mainCopy, Self.claude, parent: Self.repo)])
        let ofMain = try #require(main.scope(ofFolder: mainCopy))
        #expect(Self.keys(ofMain.folders) == Self.keys([mainCopy, Self.repo]))
        #expect(ofMain.name == "main")
        #expect(!Self.keys(ofMain.readOnly).contains(EditScopeFacts.key(Self.repo)))
    }

    @Test("A workspace being created is in nobody's read-only folders; its own agent edits only its folder")
    func creating() throws {
        var facts = Self.repository()
        let created = Self.folder("location/repo/ws-4")
        facts.creating = [created]
        let other = try #require(facts.scope(ofFolder: Self.folder("location/repo/ws-3")))
        #expect(!Self.keys(other.readOnly).contains(EditScopeFacts.key(created)))
        let own = try #require(facts.scope(ofFolder: created))
        #expect(own.name == "ws-4")
        #expect(own.folders == [created])
        #expect(own.extraFolders.isEmpty)
    }

    @Test("A single repository leaves out the worktrees a workspace of several repositories made in it")
    func othersGroupWorktree() throws {
        let theirs = Self.folder("location/ivroshe/ws-1/repo")
        let facts = Self.repository([
            Self.entry(theirs, .workspace, branch: "ws-1", marker: Self.marker(name: "ws-1", groupID: UUID()))
        ])
        let scope = try #require(facts.scope(ofFolder: Self.folder("location/repo/ws-3")))
        #expect(!Self.keys(scope.readOnly).contains(EditScopeFacts.key(theirs)))
    }

    /// A folder of several repositories without git, `ivroshe`, with projects api, docs and web, and two workspaces:
    /// `ws-1` of api and web, `ws-2` of web and docs.
    private struct Several {
        let root: URL
        let ws1: URL
        let ws2: URL
        let first: WorkspaceGroup
        let second: WorkspaceGroup
        let facts: EditScopeFacts

        init() {
            let root = EditScopeFactsTests.folder("ivroshe")
            self.root = root
            ws1 = EditScopeFactsTests.folder("location/ivroshe/ws-1")
            ws2 = EditScopeFactsTests.folder("location/ivroshe/ws-2")
            let projects = ["api", "docs", "web"].map { root.appending(path: $0, directoryHint: .isDirectory) }
            func group(_ name: String, _ folder: URL, _ names: [String]) -> WorkspaceGroup {
                WorkspaceGroup(
                    name: name,
                    branch: name,
                    root: root,
                    folder: folder,
                    members: names.map { name in
                        WorkspaceGroup.Member(
                            project: root.appending(path: name, directoryHint: .isDirectory),
                            worktree: folder.appending(path: name, directoryHint: .isDirectory),
                            base: "main"
                        )
                    }
                )
            }
            let groups = [group("ws-1", ws1, ["api", "web"]), group("ws-2", ws2, ["web", "docs"])]
            first = groups[0]
            second = groups[1]
            let members = projects.map { project in
                let name = project.lastPathComponent
                let worktrees = groups.filter { $0.member(of: project) != nil }.map { group in
                    EditScopeFactsTests.entry(
                        group.folder.appending(path: name, directoryHint: .isDirectory),
                        .workspace,
                        branch: group.branch,
                        marker: EditScopeFactsTests.marker(name: group.name, groupID: group.id)
                    )
                }
                return EditScopeFacts.Member(
                    path: project,
                    listed: Inventory(entries: [EditScopeFactsTests.entry(project, .main, branch: "main")] + worktrees)
                )
            }
            facts = EditScopeFacts(
                project: root,
                layout: WorktreeLayout(root: EditScopeFactsTests.folder("location"), repoKey: "ivroshe"),
                listed: nil,
                members: members,
                groups: groups
            )
        }
    }

    @Test("The agent edits its folder and projects; a project left out, the root and another workspace are read-only")
    func workspaceOfSeveral() throws {
        let several = Several()
        let scope = try #require(several.facts.scope(ofFolder: several.ws1))
        let folders = Self.keys(scope.folders)
        #expect(folders == Self.keys([several.ws1] + several.first.members.map(\.worktree)))
        let docs = several.root.appending(path: "docs", directoryHint: .isDirectory)
        #expect(scope.projectsLeftOut.map(EditScopeFacts.key) == [EditScopeFacts.key(docs)])
        let readOnly = Self.keys(scope.readOnly)
        #expect(readOnly.contains(EditScopeFacts.key(several.root)))
        #expect(readOnly.contains(EditScopeFacts.key(docs)))
        #expect(readOnly.contains(EditScopeFacts.key(several.ws2)))
        #expect(readOnly.isSuperset(of: Self.keys(several.second.members.map(\.worktree))))
        #expect(readOnly.isDisjoint(with: folders))
        #expect(scope.name == "ws-1")
        let agents = WorktreeLocation.agentsPath(root: Self.folder("location"), key: "ivroshe", workspace: "ws-1")
        #expect(scope.extraFolders == [agents])
        let refusal = scope.refusal(of: docs.appending(path: "README.md").path(percentEncoded: false), inProject: docs)
        #expect(refusal.contains("is in project docs, which workspace"))
        #expect(refusal.contains("add_workspace_project"))
        // The root has no git: its files are links to one original.
        #expect(scope.sharedRoot.map { EditScopeFacts.key($0.root) } == EditScopeFacts.key(several.root))
        #expect(scope.sharedRoot?.projects.count == 3)
    }

    @Test("A tab in one project's worktree of a workspace of several repositories is that workspace's")
    func projectOfSeveral() throws {
        let several = Several()
        let api = several.ws1.appending(path: "api", directoryHint: .isDirectory)
        let scope = try #require(several.facts.scope(ofFolder: api))
        #expect(scope.name == "ws-1")
        #expect(Self.keys(scope.folders) == Self.keys([api] + several.first.members.map(\.worktree)))
        #expect(scope.projectsLeftOut.count == 1)
    }
}
