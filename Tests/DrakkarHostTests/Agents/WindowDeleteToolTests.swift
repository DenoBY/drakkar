import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// `delete_workspace` that this Mac's window asks for its agents: the engine goes by what the window tells of the
/// Delete, refuses in the words a server's agent reads and returns what the Delete did for the window to show.
@Suite("delete_workspace for this Mac's window")
struct WindowDeleteToolTests {
    /// A server with a workspace made by its client, no agent in it, and the panes `pane-main` and `pane-ws`.
    private struct Fixture {
        let server: ToolServer
        let layout: WorktreeLayout
        let folder: URL
        let name: String

        var key: String { PathKey.normalized(folder) }

        /// The Delete the window tells for the agent of `caller`, as Review asks for it, of the folder `workspace`
        /// in its request, the workspace's by default.
        func facts(
            caller: String,
            unsentNotes: Int = 0,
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
                branchChoice: .ifMerged,
                unsentNotes: unsentNotes
            )
            let request = WorkspaceDeleteRequest(
                project: server.repository,
                layout: layout,
                workspace: workspace ?? folder,
                caller: caller,
                told: told
            )
            let params = WorkspaceDeleteParams(request: request, id: UUID(), undoSeconds: 60)
            return WorkspaceChangeFacts(workspace: key, delete: .workspace(params))
        }

        /// `delete_workspace` from this Mac's window, of the workspace by name from the main checkout, of its own from
        /// the workspace.
        func delete(
            _ facts: WorkspaceChangeFacts,
            as agentID: String = "pane-main",
            rows: WorkspaceRowsFacts = WorkspaceRowsFacts(rows: [], creating: [])
        ) async -> AgentToolAnswer {
            await server.engine.answerClientTool(
                AgentToolParams(
                    agentID: agentID,
                    tool: DrakkarMCPTools.deleteWorkspace,
                    arguments: agentID == "pane-main" ? ["workspace": .string(name)] : [:],
                    rows: rows,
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

    private static func kept(_ reason: String) -> WorkspaceToolChange {
        .deleted(DeleteDone(outcome: .kept(DeleteRefusal(reason: reason))))
    }

    private static func kept(_ hold: WorkspaceHold, of name: String) -> WorkspaceToolChange {
        .deleted(DeleteDone(outcome: .kept(DeleteRefusal(hold, of: name))))
    }

    @Test("What the window holds, shows and tells keeps the workspace, refused with what the window shows")
    func windowFactsRefuse() async throws {
        let fixture = try await fixture()
        let busy = await fixture.delete(fixture.facts(caller: "pane-main", hold: .beingFinished))
        #expect(busy.isError && busy.text == "Not deleted: \(WorkspaceHold.beingFinished.sentence(of: fixture.name))")
        #expect(busy.change == Self.kept(.beingFinished, of: fixture.name))
        let row = WorkspaceRowsFacts.Row(
            path: fixture.key,
            note: "No tab open",
            agent: nil,
            agentDetail: nil,
            setup: .ok,
            setupError: nil,
            fullSetup: nil,
            merged: false,
            busy: .creating
        )
        let creating = await fixture.delete(
            fixture.facts(caller: "pane-main"),
            rows: WorkspaceRowsFacts(rows: [row], creating: [])
        )
        let stillCreated = WorkspaceHold.beingCreated.sentence(of: fixture.name)
        #expect(creating.text == "Not deleted: \(stillCreated)")
        #expect(creating.change == Self.kept(.beingCreated, of: fixture.name))
        let notes = await fixture.delete(fixture.facts(caller: "pane-main", unsentNotes: 1))
        #expect(
            notes.isError && notes.text == "Not deleted: \(fixture.name) has 1 unsent review note.",
            "\(notes.text)"
        )
        guard case .deleted(let done)? = notes.change, case .kept(let refusal) = done.outcome else {
            Issue.record("expected the Delete kept, got \(String(describing: notes.change))")
            return
        }
        #expect(refusal.reason == "\(fixture.name) has 1 unsent review note.")
        #expect(refusal.notice == "It has 1 unsent review note.")
        #expect(FileManager.default.fileExists(atPath: fixture.folder.path(percentEncoded: false)))
        await fixture.server.finish()
    }

    @Test("Without the window's facts the engine refuses: its Review is not ready")
    func noFacts() async throws {
        let fixture = try await fixture()
        let answer = await fixture.server.engine.answerClientTool(
            AgentToolParams(
                agentID: "pane-main",
                tool: DrakkarMCPTools.deleteWorkspace,
                arguments: ["workspace": .string(fixture.name)]
            ),
            origin: "mac"
        )
        #expect(answer.isError && answer.text == AgentDelete.reviewNotReady && answer.change == nil)
        await fixture.server.finish()
    }

    @Test("Its own workspace waits for the turn's end; another goes now under the window's id, for it to show")
    func ownDeferredOtherDeleted() async throws {
        let fixture = try await fixture()
        let own = await fixture.delete(fixture.facts(caller: "pane-ws"), as: "pane-ws")
        #expect(!own.isError && own.text == "\(fixture.name) is deleted with its branch when this turn ends.")
        #expect(own.change == .deferred(.deferred(keptBranch: nil)))
        #expect(await fixture.server.engine.isolated { $0.removals.deferred["pane-ws"] != nil })

        let facts = fixture.facts(caller: "pane-main")
        let deleted = await fixture.delete(facts)
        #expect(!deleted.isError, "\(deleted.text)")
        #expect(
            deleted.text
                == "Deleted \(fixture.name) with its branch; the user can undo it in Drakkar for 2 minutes."
        )
        guard case .deleted(let done)? = deleted.change, case .removed = done.outcome else {
            Issue.record("expected the removal, got \(String(describing: deleted.change))")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path(percentEncoded: false)))
        await fixture.server.finish()
    }

    @Test("A request of another folder or another caller than the call's deletes nothing")
    func mismatchingRequestRefused() async throws {
        let fixture = try await fixture()
        let changed = Self.kept(RemovalSnapshot.changedMeanwhile)
        let otherFolder = await fixture.delete(
            fixture.facts(caller: "pane-main", workspace: fixture.server.repository)
        )
        #expect(otherFolder.isError && otherFolder.change == changed, "\(otherFolder.text)")
        let otherCaller = await fixture.delete(fixture.facts(caller: "pane-ws"))
        #expect(otherCaller.isError && otherCaller.change == changed, "\(otherCaller.text)")
        #expect(otherCaller.text == "Not deleted: \(RemovalSnapshot.changedMeanwhile)")
        #expect(FileManager.default.fileExists(atPath: fixture.folder.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: fixture.server.repository.path(percentEncoded: false)))
        await fixture.server.finish()
    }
}
