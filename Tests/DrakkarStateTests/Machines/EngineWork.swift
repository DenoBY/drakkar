import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// What this Mac's host keeps of the work of the workspaces agents created, for the tests that follow it: the window
/// takes only its counts.
extension EngineHookRelay {
    /// The engine's last report of each workspace an agent created, by its key; empty without an engine.
    func reports() async -> [String: WorkspaceWork.Report] {
        guard let engine = engine.withLock({ $0 }) else { return [:] }
        await engine.waitForQueued()
        return await engine.isolated { $0.work.kept.reports }
    }

    /// True while the engine holds a wait for reports of the end of turn of the pane `agentID`, after the hooks queued
    /// before.
    func waitsForReports(ofAgent agentID: String) async -> Bool {
        guard let engine = engine.withLock({ $0 }) else { return false }
        await engine.waitForQueued()
        return await engine.isolated { $0.work.waits.reports[agentID] != nil }
    }

    /// Tells the engine of the creations of a fake repository, as its own creations do: the workspace a creation makes
    /// holds the agent that asked for it before its project's list has it.
    func creationNotes() -> FakeWorktrees.CreationNotes {
        FakeWorktrees.CreationNotes(
            started: { [self] project, options, workspace in
                let creation = EditScopes.Creation(
                    project: project,
                    folder: workspace.path,
                    branch: workspace.branch,
                    createdBy: options.createdBy,
                    requester: AgentRequester(pane: options.paneID, session: options.sessionID)
                )
                engine.withLock { $0 }?.editScopes.creating(workspace.path, as: creation)
            },
            ended: { [self] folder in engine.withLock { $0 }?.editScopes.created(folder) }
        )
    }

    /// The workspaces agents created, as the engine's last count of what holds them found them; empty without an
    /// engine.
    func counted() async -> [WorkspaceWork.Child] {
        guard let engine = engine.withLock({ $0 }) else { return [] }
        await engine.waitForQueued()
        return await engine.isolated { $0.work.waits.count.children.map(\.child) }
    }

    /// The context a session of the pane `agentID` starting on `session` for `reason` gets, as its `SessionStart`
    /// hook's answer has it after the hooks queued before: the reports it missed count as given then; `nil` for none.
    func sessionStartContext(ofAgent agentID: String, session: String, reason: SessionStartReason?) async -> String? {
        guard let engine = engine.withLock({ $0 }) else { return nil }
        await engine.waitForQueued()
        return await engine.isolated {
            await $0.work.sessionStartContext(
                ofAgent: agentID,
                agent: .claude,
                session: session,
                reason: reason,
                on: $0
            )
        }
    }

    /// The context the engine answers a hook of the pane `agentID` with, read as the hook server hands it over: `hook`
    /// is its body; `nil` when the answer adds none.
    func context(answering hook: String, ofAgent agentID: String) async -> String? {
        guard let receipt = await receiveHook(Data(hook.utf8), of: .claude, agentID: agentID),
            let json = try? JSONSerialization.jsonObject(with: Data(receipt.answer.body)) as? [String: Any],
            let specific = json["hookSpecificOutput"] as? [String: Any]
        else { return nil }
        return specific["additionalContext"] as? String
    }
}
