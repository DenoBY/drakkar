import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// `merge_workspace` on real repositories: Review's Merge run for an agent, its answer and its notices.
@Suite("merge_workspace", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MergeWorkspaceToolTests {
    private static let skill = ".claude/skills/build/SKILL.md"

    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel
        let broker: AgentWorkspaceBroker
        /// The pane of the main checkout's agent.
        let mainAgent: String
        /// The pane of the workspace's agent.
        let ownAgent: String

        var repo: URL { disk.repo() }
        var name: String { broker.id(of: workspace, in: project) }
        var review: ReviewStore { disk.center.store(for: project) }
    }

    /// A repository opened with one workspace that has a commit of its own; `agentFiles` keeps
    /// `.claude/` out of git with a skill on disk first.
    private func fixture(agentFiles: Bool = false, commit: Bool = true) async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        if agentFiles {
            try disk.write(".gitignore", ".claude/\n", in: repo)
            try await disk.commitAll("ignore", in: repo)
            try disk.write(Self.skill, "one\ntwo\nthree\nfour\n", in: repo)
        }
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        if commit {
            try disk.write("work.txt", "work\n", in: workspace.path)
            try await disk.commitAll("work", in: workspace.path)
            await refresh(project)
        }
        let main = try #require(project.addTab(in: repo, kind: .shell, start: nil).orderedPanes.first)
        let own = try #require(project.tabs(for: workspace).first?.orderedPanes.first)
        return Fixture(
            disk: disk,
            project: project,
            workspace: workspace,
            broker: AgentWorkspaceBroker(app: disk.app),
            mainAgent: main.agentID,
            ownAgent: own.agentID
        )
    }

    private func refresh(_ project: ProjectStore) async {
        await project.refreshGit()
        await project.agentFileCheckTask?.value
    }

    private func merge(
        _ fixture: Fixture,
        _ arguments: [String: LSPAny],
        by agent: String? = nil
    ) async -> MCPToolResult {
        await fixture.broker.call(
            tool: DrakkarMCPTools.mergeWorkspace,
            arguments: arguments,
            agentID: agent ?? fixture.mainAgent
        )
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    private func head(_ folder: URL, _ disk: DiskWorkspaces) async throws -> String {
        try await disk.git("rev-parse", "HEAD", in: folder)
    }

    // MARK: - Merged

    @Test("The main checkout's agent merges a workspace as Review does: a merge commit, the merged notice")
    func merged() async throws {
        let fixture = try await fixture()
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.hasPrefix("Merged \(fixture.workspace.name) into main: 1 commit, 1 file."))
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        let parents = try await fixture.disk.git("rev-list", "--parents", "-n", "1", "HEAD", in: fixture.repo)
        #expect(parents.split(separator: " ").count == 3)
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(fixture.workspace.isMerged)
        guard case .merged(_, let target, 1, 1, false, nil, _, _)? = fixture.review.notice else {
            Issue.record("expected the merged notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(target == "main")
    }

    @Test("delete: true deletes the merged workspace, its branch and its tab")
    func mergedAndDeleted() async throws {
        let fixture = try await fixture()
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("Deleted \(fixture.workspace.name) with its branch and tab."))
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(fixture.project.tabs(for: fixture.workspace).isEmpty)
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        guard case .merged(_, _, _, _, true, _, _, _)? = fixture.review.notice else {
            Issue.record(
                "expected the merged notice with the deletion, got \(String(describing: fixture.review.notice))"
            )
            return
        }
    }

    @Test("delete: true keeps a workspace with uncommitted files, merges its commits and says why")
    func keptWithReason() async throws {
        let fixture = try await fixture()
        try fixture.disk.write("draft.txt", "draft\n", in: fixture.workspace.path)
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.hasPrefix("Merged"))
        #expect(
            result.text.contains(
                "Uncommitted files stayed in \(fixture.workspace.name) and were not merged: draft.txt."
            )
        )
        #expect(result.text.contains("\(fixture.workspace.name) was kept, not deleted: Uncommitted files: draft.txt."))
        #expect(fixture.disk.exists(fixture.workspace.path.appending(path: "draft.txt")))
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        guard case .failure(let title, let detail)? = fixture.review.notice else {
            Issue.record("expected the kept notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "Merged; \(fixture.workspace.name) kept")
        #expect(detail == "Uncommitted files: draft.txt.")
    }

    @Test("delete: true keeps a workspace whose agent is working when the main checkout's agent merges it")
    func keptWhileItsAgentWorks() async throws {
        let fixture = try await fixture()
        fixture.disk.app.handle(HookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(result.text.contains("was kept, not deleted: An agent in it is working."), "\(result.text)")
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("A workspace's agent deleting its own workspace keeps it while another agent there works")
    func keptWhileAnotherOwnAgentWorks() async throws {
        let fixture = try await fixture()
        let second = try #require(
            fixture.project.addTab(in: fixture.workspace.path, kind: .shell, start: nil).orderedPanes.first
        )
        fixture.disk.app.handle(HookEvent(name: .userPromptSubmit, sessionID: "own", agentID: fixture.ownAgent))
        fixture.disk.app.handle(HookEvent(name: .userPromptSubmit, sessionID: "second", agentID: second.agentID))
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(result.text.hasPrefix("Merged"), "\(result.text)")
        #expect(result.text.contains("was kept, not deleted: An agent in it is working."))
        #expect(fixture.disk.exists(fixture.workspace.path))
    }

    @Test("A workspace's working agent merges and deletes its own workspace: the call itself is its work")
    func ownAgentDeletesItsWorkspace() async throws {
        let fixture = try await fixture()
        fixture.disk.app.handle(HookEvent(name: .userPromptSubmit, sessionID: "ws", agentID: fixture.ownAgent))
        let result = await merge(fixture, ["delete": true], by: fixture.ownAgent)
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("Deleted \(fixture.workspace.name) with its branch and tab."))
        #expect(!fixture.disk.exists(fixture.workspace.path))
    }

    // MARK: - Conflicts

    @Test("A code conflict merges nothing: main, the workspace and their files stay as they were")
    func codeConflict() async throws {
        let fixture = try await fixture(commit: false)
        let disk = fixture.disk
        try disk.write("shared.txt", "main's\n", in: fixture.repo)
        try await disk.commitAll("main's", in: fixture.repo)
        try disk.write("shared.txt", "workspace's\n", in: fixture.workspace.path)
        try await disk.commitAll("workspace's", in: fixture.workspace.path)
        await refresh(fixture.project)
        let mainHead = try await head(fixture.repo, disk)
        let ownHead = try await head(fixture.workspace.path, disk)

        let result = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(result.isError)
        #expect(
            result.text.hasPrefix(
                "Not merged: \(fixture.workspace.name) can't merge cleanly into main. Nothing changed."
            )
        )
        #expect(result.text.contains("Conflicts: shared.txt"))
        #expect(result.text.contains("merge main into the workspace's branch"))
        #expect(try await head(fixture.repo, disk) == mainHead)
        #expect(try await head(fixture.workspace.path, disk) == ownHead)
        #expect(try await disk.git("status", "--porcelain", in: fixture.repo).isEmpty)
        #expect(read("shared.txt", in: fixture.repo) == "main's\n")
        #expect(disk.exists(fixture.workspace.path))
        #expect(fixture.review.dialog == nil)
        guard case .failure(let title, _)? = fixture.review.notice else {
            Issue.record("expected a notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "\(fixture.workspace.name) not merged")
    }

    @Test("An agent-file conflict merges nothing and marks the file; settled, the next call merges and carries it")
    func agentFileConflictThenMerge() async throws {
        let fixture = try await fixture(agentFiles: true, commit: false)
        let disk = fixture.disk
        let path = fixture.workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: fixture.repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        try await disk.commitAll("work", in: path)
        await refresh(fixture.project)
        let mainHead = try await head(fixture.repo, disk)

        let first = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(first.isError)
        #expect(first.text.contains("Conflicts: \(Self.skill) (agent file)."), "\(first.text)")
        let marked = WorkspaceEnvironment.path(of: path.appending(path: Self.skill))
        #expect(first.text.contains("between conflict markers: \(marked)."))
        #expect(first.text.hasSuffix("then call merge_workspace again to merge."))
        #expect(try await head(fixture.repo, disk) == mainHead)
        #expect(read(Self.skill, in: fixture.repo) == "one\nmain's\nthree\nfour\n")
        let joined = try #require(read(Self.skill, in: path))
        #expect(joined.contains("<<<<<<<") && joined.contains("main's") && joined.contains("workspace's"))

        let unsettled = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(unsettled.isError)
        #expect(
            unsettled.text == "Not merged: Conflict markers are still in \(Self.skill). Settle them, then merge again."
        )
        #expect(try await head(fixture.repo, disk) == mainHead)

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: path)
        let settled = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!settled.isError, "\(settled.text)")
        #expect(settled.text.contains("Carried 1 agent file into main."))
        #expect(read("work.txt", in: fixture.repo) == "work\n")
        #expect(read(Self.skill, in: fixture.repo) == "one\nboth\nthree\nfour\n")
    }

    @Test("Merged outside Drakkar with an agent file not carried: the call marks it, and once settled only carries")
    func mergedCodeThenCarry() async throws {
        let fixture = try await fixture(agentFiles: true, commit: false)
        let disk = fixture.disk
        let path = fixture.workspace.path
        try disk.write(Self.skill, "one\nmain's\nthree\nfour\n", in: fixture.repo)
        try disk.write(Self.skill, "one\nworkspace's\nthree\nfour\n", in: path)
        try disk.write("work.txt", "work\n", in: path)
        try await disk.commitAll("work", in: path)
        await refresh(fixture.project)
        try await disk.git("merge", "--quiet", "--no-edit", try #require(fixture.workspace.branch), in: fixture.repo)
        await refresh(fixture.project)
        #expect(fixture.workspace.isMerged)
        #expect(!fixture.workspace.agentFileConflicts.isEmpty)
        let mainHead = try await head(fixture.repo, disk)

        let first = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!first.isError, "\(first.text)")
        #expect(first.text.hasPrefix("\(fixture.workspace.name) is already merged into main."))
        #expect(
            first.text.contains("Agent files not carried into main: SKILL.md not carried: main changed the same lines.")
        )
        #expect(first.text.hasSuffix("then call merge_workspace again to carry them."))
        #expect(disk.exists(path))
        #expect(read(Self.skill, in: path)?.contains("<<<<<<<") == true)

        try disk.write(Self.skill, "one\nboth\nthree\nfour\n", in: path)
        let second = await merge(fixture, ["workspace": .string(fixture.name), "delete": true])
        #expect(!second.isError, "\(second.text)")
        #expect(second.text.contains("Carried 1 agent file into main."))
        #expect(second.text.contains("Deleted \(fixture.workspace.name) with its branch and tab."))
        #expect(read(Self.skill, in: fixture.repo) == "one\nboth\nthree\nfour\n")
        #expect(try await head(fixture.repo, disk) == mainHead)
        #expect(!disk.exists(path))
    }

    // MARK: - Refused

    @Test("A workspace without commits of its own is refused, with a notice")
    func noCommits() async throws {
        let fixture = try await fixture(commit: false)
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(result.isError)
        #expect(result.text == "Not merged: \(fixture.workspace.name) has no commits to merge.")
        try fixture.disk.write("draft.txt", "draft\n", in: fixture.workspace.path)
        await refresh(fixture.project)
        let draft = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(draft.text.hasSuffix("only uncommitted changes. Commit them first."))
        guard case .failure(let title, _)? = fixture.review.notice else {
            Issue.record("expected a notice, got \(String(describing: fixture.review.notice))")
            return
        }
        #expect(title == "\(fixture.workspace.name) not merged")
    }

    @Test("A workspace being merged or removed is refused, and nothing is merged")
    func busy() async throws {
        let fixture = try await fixture()
        fixture.project.finishingByUser.insert(PathKey.normalized(fixture.workspace.path))
        let result = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(result.isError)
        #expect(result.text.contains("It is being merged or removed right now."))
        #expect(read("work.txt", in: fixture.repo) == nil)
    }

    @Test("A workspace merged already with nothing to carry says so")
    func alreadyMerged() async throws {
        let fixture = try await fixture()
        _ = await merge(fixture, ["workspace": .string(fixture.name)])
        await refresh(fixture.project)
        let again = await merge(fixture, ["workspace": .string(fixture.name)])
        #expect(!again.isError)
        #expect(again.text == "\(fixture.workspace.name) is already merged into main. Nothing to merge or carry.")
    }

    // MARK: - Which workspace

    @Test("An unknown workspace, main, or none from the main checkout is an error")
    func wrongWorkspace() async throws {
        let fixture = try await fixture()
        let unknown = await merge(fixture, ["workspace": "ws-99"])
        #expect(unknown.isError)
        #expect(unknown.text.hasPrefix("No workspace ws-99"))
        let main = await merge(fixture, ["workspace": "main"])
        #expect(main.isError)
        #expect(main.text.hasPrefix("main is the project's main checkout"))
        let none = await merge(fixture, [:])
        #expect(none.isError)
        #expect(none.text.hasPrefix("`workspace` is required in the main checkout"))
        let stranger = await fixture.broker.call(
            tool: DrakkarMCPTools.mergeWorkspace,
            arguments: [:],
            agentID: "no-such-pane"
        )
        #expect(stranger.isError)
        #expect(read("work.txt", in: fixture.repo) == nil)
    }

    @Test("A workspace's agent merges its own workspace, named or not, but no other")
    func permission() async throws {
        let fixture = try await fixture()
        let other = try await fixture.disk.newWorkspace(in: fixture.project)
        let otherName = fixture.broker.id(of: other, in: fixture.project)
        let refused = await merge(fixture, ["workspace": .string(otherName)], by: fixture.ownAgent)
        #expect(refused.isError)
        #expect(refused.text.hasPrefix("Only the agent in the main checkout merges other workspaces"))
        let fromOther = try #require(fixture.project.tabs(for: other).first?.orderedPanes.first?.agentID)
        let alsoRefused = await merge(fixture, ["workspace": .string(fixture.name)], by: fromOther)
        #expect(alsoRefused.isError)
        #expect(read("work.txt", in: fixture.repo) == nil)

        let own = await merge(fixture, [:], by: fixture.ownAgent)
        #expect(!own.isError, "\(own.text)")
        #expect(own.text.hasPrefix("Merged \(fixture.workspace.name) into main"))
        #expect(read("work.txt", in: fixture.repo) == "work\n")
    }
}
