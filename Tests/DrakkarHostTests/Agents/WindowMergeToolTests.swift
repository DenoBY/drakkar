import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// `merge_workspace` that this Mac's window asks for its agents: the engine goes by what the window tells of the Merge,
/// refuses in the words a server's agent reads and returns what the Merge did for the window to show.
@Suite("merge_workspace for this Mac's window")
struct WindowMergeToolTests {
    /// A server with a workspace made by its client with a commit of its own, no agent in it, and the panes `pane-main`
    /// and `pane-ws`.
    private struct Fixture {
        let server: ToolServer
        let layout: WorktreeLayout
        let folder: URL
        let name: String

        var key: String { PathKey.normalized(folder) }

        /// The Merge the window tells for the agent of `caller`, as Review asks for it, the Delete after it under
        /// `delete`, of the folder `workspace` in its request, the workspace's by default.
        func facts(
            caller: String,
            delete: UUID = UUID(),
            hold: WorkspaceChangeFacts.Hold? = nil,
            workspace: URL? = nil
        ) -> WorkspaceChangeFacts {
            guard hold == nil else { return WorkspaceChangeFacts(workspace: key, hold: hold) }
            let told = DeleteTold(
                name: name,
                toolName: name,
                mergedTip: nil,
                agentFilesBaseName: nil,
                preferences: ProjectPreferences(root: server.repository),
                branchChoice: .ifMerged
            )
            let request = MergeRequest(
                project: server.repository,
                layout: layout,
                workspace: workspace ?? folder,
                caller: caller,
                told: told
            )
            let merge = WorkspaceChangeFacts.Merge(request: .workspace(request), delete: delete, undoSeconds: 60)
            return WorkspaceChangeFacts(workspace: key, merge: merge)
        }

        /// `merge_workspace` from this Mac's window, of the workspace by name from the main checkout, of its own from
        /// the workspace.
        func merge(_ facts: WorkspaceChangeFacts?, as agentID: String = "pane-main", delete: Bool = false) async
            -> AgentToolAnswer
        {
            var arguments: [String: JSONValue] = agentID == "pane-main" ? ["workspace": .string(name)] : [:]
            if delete { arguments["delete"] = true }
            return await server.engine.answerClientTool(
                AgentToolParams(
                    agentID: agentID,
                    tool: DrakkarMCPTools.mergeWorkspace,
                    arguments: arguments,
                    change: facts
                ),
                origin: "mac"
            )
        }
    }

    private func fixture() async throws -> Fixture {
        let server = try await ToolServer(ignored: ["*.txt"])
        try await server.tell()
        let maker = HostWorkspaceMaker(client: server.client)
        let layout = try await maker.layout(
            for: server.repository,
            root: server.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: server.repository,
            layout: layout,
            preferences: ProjectPreferences(root: server.repository),
            events: { _ in }
        ).workspace
        try Data("work\n".utf8).write(to: made.path.appending(path: "work.md"))
        for line in [["add", "work.md"], ["commit", "-qm", "Work"]] {
            let git = ["/usr/bin/env", "git", "-C", made.path.path(percentEncoded: false)]
            let ran = try await runToEnd(git + ["-c", "user.name=t", "-c", "user.email=t@t"] + line)
            #expect(ran.status == 0, "\(ran.errors)")
        }
        let project = server.repository.path(percentEncoded: false)
        for (agentID, folder) in [("pane-main", project), ("pane-ws", made.path.path(percentEncoded: false))] {
            _ = try await server.client.call(
                .agentPlace,
                AgentPlacement(agentID: agentID, workspace: AgentWorkspace(project: project, folder: folder))
            )
        }
        let name = WorkspaceTitle.shown(renamed: nil, branch: made.branch, folderName: made.path.lastPathComponent)
        #expect(
            await eventually {
                await server.call(DrakkarMCPTools.listWorkspaces).text.contains(#""workspace":"\#(name)""#)
            }
        )
        return Fixture(server: server, layout: layout, folder: made.path, name: name)
    }

    private static func stopped(_ reason: String) -> WorkspaceToolChange {
        .merged(MergeDone(outcome: .stopped(MergeStop(reason: reason))))
    }

    private static func stopped(_ hold: WorkspaceHold, of name: String) -> WorkspaceToolChange {
        .merged(MergeDone(outcome: .stopped(MergeStop(DeleteRefusal(hold, of: name)))))
    }

    @Test("Without the window's facts the engine refuses: its Review is not ready")
    func noFacts() async throws {
        let fixture = try await fixture()
        let answer = await fixture.merge(nil)
        #expect(answer.isError && answer.text == AgentDelete.reviewNotReady && answer.change == nil)
        await fixture.server.finish()
    }

    @Test("What the window holds it for, and a Review dialog it told, refuse with what the window shows")
    func windowRefusals() async throws {
        let fixture = try await fixture()
        let busy = await fixture.merge(fixture.facts(caller: "pane-main", hold: .reviewBusy))
        #expect(busy.isError && busy.text == "Not merged: \(WorkspaceHold.reviewBusy.sentence(of: fixture.name))")
        #expect(busy.change == Self.stopped(.reviewBusy, of: fixture.name))
        let kept = await fixture.merge(fixture.facts(caller: "pane-main", hold: .kept("It went.")))
        #expect(kept.text == "Not merged: It went." && kept.change == Self.stopped("It went."))

        try await HostWorkspaceDeletes(client: fixture.server.client).tell(dialogs: [fixture.key: "Conflicts"])
        let open = await fixture.merge(fixture.facts(caller: "pane-main"))
        let reason = WorkspaceHold.openDialog("Conflicts").sentence(of: fixture.name)
        #expect(open.isError && open.text == "Not merged: \(reason)")
        #expect(open.change == Self.stopped(.openDialog("Conflicts"), of: fixture.name))
        await fixture.server.finish()
    }

    @Test("Another workspace merges with its Delete after it under the window's id, for the window to show")
    func mergedAndDeleted() async throws {
        let fixture = try await fixture()
        let delete = UUID()
        let answer = await fixture.merge(fixture.facts(caller: "pane-main", delete: delete), delete: true)
        #expect(!answer.isError, "\(answer.text)")
        #expect(
            answer.text
                == "Merged \(fixture.name) into main: 1 commit, 1 file.\nDeleted \(fixture.name) with its branch."
        )
        guard case .merged(let done)? = answer.change, case .merged(let went) = done.outcome,
            case .removed? = went.deleted?.outcome
        else {
            Issue.record("expected the merge with its Delete, got \(String(describing: answer.change))")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path(percentEncoded: false)))
        await fixture.server.finish()
    }

    @Test("Its own workspace merges now and waits for the turn's end to go")
    func ownDeferred() async throws {
        let fixture = try await fixture()
        let answer = await fixture.merge(fixture.facts(caller: "pane-ws"), as: "pane-ws", delete: true)
        #expect(!answer.isError, "\(answer.text)")
        #expect(answer.text == "Merged \(fixture.name) into main: 1 commit, 1 file. Deleted when this turn ends.")
        guard case .merged(let done)? = answer.change, case .merged(let went) = done.outcome else {
            Issue.record("expected the merge, got \(String(describing: answer.change))")
            return
        }
        #expect(went.deferred == .deferred(keptBranch: nil))
        #expect(await fixture.server.engine.isolated { $0.removals.deferred["pane-ws"] != nil })
        await fixture.server.finish()
    }

    @Test("A request of another folder or another caller than the call's merges nothing")
    func mismatchingRequestRefused() async throws {
        let fixture = try await fixture()
        let changed = Self.stopped(RemovalSnapshot.changedMeanwhile)
        let otherFolder = await fixture.merge(
            fixture.facts(caller: "pane-main", workspace: fixture.server.repository),
            delete: true
        )
        #expect(otherFolder.isError && otherFolder.change == changed, "\(otherFolder.text)")
        let otherCaller = await fixture.merge(fixture.facts(caller: "pane-ws"), delete: true)
        #expect(otherCaller.isError && otherCaller.change == changed, "\(otherCaller.text)")
        #expect(otherCaller.text == "Not merged: \(RemovalSnapshot.changedMeanwhile)")
        #expect(FileManager.default.fileExists(atPath: fixture.folder.path(percentEncoded: false)))
        await fixture.server.finish()
    }
}
