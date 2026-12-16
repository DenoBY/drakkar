#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What `merge_workspace` and `delete_workspace` did, and the answers and refusals the agent reads: the Mac's window and
// the engine of a server word them alike.

/// What a workspace tool does to a workspace other than the caller's, as its refusals name it.
package enum WorkspaceToolAction: Sendable, Hashable {
    case merge, delete, addProject

    /// A workspace a refusal lists.
    package struct Named: Sendable, Hashable {
        package var name: String
        package var branch: String?
        package var path: URL

        package init(name: String, branch: String?, path: URL) {
            self.name = name
            self.branch = branch
            self.path = path
        }
    }

    var verb: String {
        switch self {
        case .merge: "merge"
        case .delete: "delete"
        case .addProject: "add projects to"
        }
    }

    /// The verb after "the agent in the main checkout".
    var verbs: String {
        switch self {
        case .merge: "merges"
        case .delete: "deletes"
        case .addProject: "adds projects to"
        }
    }

    /// Why the main checkout is no workspace to act on.
    package var mainRefusal: String {
        switch self {
        case .merge: "main is the project's main checkout: it has nothing to merge into. Name a workspace."
        case .delete: "main is the project's main checkout: it cannot be deleted. Name a workspace."
        case .addProject: "main is the project's main checkout: it has every project already. Name a workspace."
        }
    }

    /// Why the agent of the workspace `own` may not act on another one: only on itself and its child workspaces.
    package func notYours(from own: String) -> String {
        "Only the agent in the main checkout \(verbs) other workspaces; from \(own) you may \(verb) only \(own) itself "
            + "and its child workspaces."
    }

    /// Why a call from the main checkout must name its workspace.
    package static let requiredInMain =
        "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."

    /// Why `workspace` names no workspace.
    package static let requiredName = "`workspace` is required: a workspace's name as list_workspaces gives it."

    /// The refusal of a name that several workspaces of the project share, with each one's branch and folder.
    package static func ambiguity(of name: String, among workspaces: [Named], in project: String) -> String {
        let listed = workspaces.map { workspace in
            "\(workspace.name) on branch \(workspace.branch ?? "none") in "
                + WorkspaceEnvironment.path(of: workspace.path)
        }
        return "\(name) names \(workspaces.count) workspaces of \(project): " + listed.joined(separator: "; ")
            + ". Drakkar's tools take a workspace only by its name: ask the user to rename all but one in Drakkar's "
            + "sidebar, then call again."
    }

    /// The answer to what Drakkar's window did for a call when the host no longer knows the call, as after a restart.
    package static let callForgotten =
        "Drakkar's host no longer knows this call, so what it did is unknown. Check it with list_workspaces and "
        + "workspace_settings."

    /// The refusal of a name no workspace of the project goes by.
    package static func notFound(_ name: String, in project: String) -> String {
        "No workspace \(name) in \(project); list_workspaces shows the workspaces by name."
    }
}

extension ConflictFile {
    /// `src/a.swift (2 conflicts)`, `CLAUDE.md (synced file)`: how the conflict notice and the agent's
    /// answer list it.
    package var label: String {
        if isAgentFile { return "\(path) (synced file)" }
        guard let conflicts else { return path }
        return "\(path) (" + plural(conflicts, "conflict", "conflicts") + ")"
    }
}

/// What `merge_workspace` did, for the agent's answer.
package struct AgentMerge: Sendable, Hashable {
    package enum Outcome: Sendable, Hashable {
        /// The branch went in: its commits, touching `files` files.
        case merged(commits: Int, files: Int)
        /// The branch was in the target already; at most its agent files were carried.
        case alreadyMerged
        /// Nothing merged: these files conflict; `withUncommittedChanges` when only the target's
        /// uncommitted changes are in the way.
        case conflict([ConflictFile], withUncommittedChanges: Bool)
        /// Nothing merged, for this reason.
        case refused(String)
        /// This Mac's host did not say whether the branch went in: it may have.
        case unknown

        /// True when the branch went in now.
        package var isMerged: Bool {
            if case .merged = self { return true }
            return false
        }
    }

    package var outcome: Outcome
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    package var workspace: String
    /// The branch it merges into.
    package var target: String
    /// The folder of the workspace.
    package var folder: URL
    /// Agent files carried into the target.
    package var carried = 0
    /// Agent files left uncarried, with why.
    package var notCarried: [AgentFileConflict] = []
    /// Agent files that got the target's lines between conflict markers, relative to ``folder``.
    package var markers: [String] = []
    package var deleted = false
    /// True when the workspace is the caller's own and goes once the caller's turn ends.
    package var deletesAfterTurn = false
    /// True when Drakkar removes the merged workspace by itself: an agent asked for it and no Delete was.
    package var deletesByItself = false
    /// Why the workspace stayed although Delete was asked for.
    package var kept: String?
    /// True when this Mac's host did not say how the Delete asked for went: it may have run.
    package var deleteUnknown = false
    /// The stash commit the target's uncommitted changes stay in.
    package var stash: String?

    package init(outcome: Outcome, workspace: String, target: String, folder: URL) {
        self.outcome = outcome
        self.workspace = workspace
        self.target = target
        self.folder = folder
    }
}

/// What `delete_workspace` did, for the agent's answer.
package struct AgentDelete: Sendable, Hashable {
    package enum Outcome: Sendable, Hashable {
        case deleted
        /// The caller's own workspace, which goes once the caller's turn ends.
        case deletesAfterTurn
        /// Nothing deleted, for this reason.
        case refused(String)
        /// The host did not say how the Delete went: it may have run.
        case unknown
    }

    package var outcome: Outcome
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    package var workspace: String
    /// The branch that stays, as Settings say: `nil` when it goes with the workspace.
    package var keptBranch: String?
    /// The programs agents left running there that Delete stopped first: `ugrep (pid 812)`.
    package var stopped: [String] = []
    /// Those of them still running after Delete tried to stop them.
    package var stillRunning: [String] = []

    package init(outcome: Outcome, workspace: String, keptBranch: String? = nil) {
        self.outcome = outcome
        self.workspace = workspace
        self.keptBranch = keptBranch
    }
}

/// What `delete_workspace` did to a workspace of several repositories, for the agent's answer.
package struct AgentGroupDelete: Sendable, Hashable {
    package enum Outcome: Sendable, Hashable {
        /// Every project went, and the folder with them.
        case deleted
        /// Some projects went; those in ``AgentGroupDelete/kept`` stay, and the folder with them.
        case partly(String)
        /// The caller's own workspace, which goes once the caller's turn ends.
        case deletesAfterTurn
        /// Nothing deleted, for this reason.
        case refused(String)
        /// The host did not say how the Delete went: it may have run.
        case unknown
    }

    package var outcome: Outcome
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    package var workspace: String
    /// The projects whose worktrees went, by name.
    package var deleted: [String] = []
    /// The projects whose worktrees stay, by name.
    package var kept: [String] = []
    /// The branch that stays in every project, as Settings say: `nil` when it goes with the workspace.
    package var keptBranch: String?

    package init(outcome: Outcome, workspace: String) {
        self.outcome = outcome
        self.workspace = workspace
    }
}

extension AgentMerge {
    /// True when nothing went in: the answer is an error.
    package var isError: Bool {
        switch outcome {
        case .merged, .alreadyMerged: false
        case .conflict, .refused, .unknown: true
        }
    }

    /// Why `name`, which is no workspace Drakkar made, does not merge.
    package static func notWorkspace(_ name: String) -> String {
        "\(name) is not a workspace: only workspaces merge."
    }

    /// Why an agent's merge of `subject` stopped when it changed since the merge read it a moment before.
    package static func changedMeanwhile(_ subject: String) -> String {
        "\(subject) changed while the merge started. Try again."
    }

    /// Why a merge stopped when its synced files were not carried, for `reason`.
    package static func notCarried(_ reason: String) -> String {
        "Its synced files were not carried: \(reason)"
    }

    /// True when Drakkar removes a merged workspace by itself once its agents stop: an agent made it, no Delete was
    /// asked for or ran, and the user did not bring it back from the trash.
    package static func deletesByItself(
        deleteAsked: Bool,
        createdBy: WorkspaceCreator,
        merged: Bool,
        deleted: Bool,
        cameBackFromTrash: Bool
    ) -> Bool {
        !deleteAsked && createdBy == .agent && merged && !deleted && !cameBackFromTrash
    }

    /// The answer to `merge_workspace`: what happened, then what the agent can do next.
    package func answer(undo: Duration) -> String {
        let merge = self
        let name = merge.workspace
        let minutes = Int(undo.components.seconds / 60)
        let goes =
            " Drakkar deletes it on its own once its agents stop working; Undo for "
            + plural(minutes, "minute", "minutes") + "."
        let target = merge.target
        var lines: [String] = []
        switch merge.outcome {
        case .refused(let reason):
            return "Not merged: \(reason)"
        case .unknown:
            return "Whether \(name) was merged is unknown: Drakkar's host did not say. Check it with list_workspaces."
        case .conflict(let files, let withUncommitted):
            let changed = merge.markers.isEmpty ? "Nothing changed." : "Nothing was merged."
            lines.append("Not merged: \(name) can't merge cleanly into \(target). \(changed)")
            lines.append("Conflicts: " + files.map(\.label).joined(separator: ", ") + ".")
            lines += Self.conflictAdvice(merge, files: files, withUncommitted: withUncommitted)
            return lines.joined(separator: "\n")
        case .merged(let commits, let files):
            lines.append(
                "Merged \(name) into \(target): " + plural(commits, "commit", "commits") + ", "
                    + plural(files, "file", "files") + "."
                    + (merge.deletesAfterTurn ? " Deleted when this turn ends." : "")
                    + (merge.deletesByItself ? goes : "")
            )
        case .alreadyMerged:
            lines.append(
                "\(name) is already merged into \(target)."
                    + (merge.carried == 0 && merge.notCarried.isEmpty ? " Nothing to merge or carry." : "")
                    + (merge.deletesAfterTurn ? " Deleted when this turn ends." : "")
            )
        }
        if merge.carried > 0 {
            lines.append(
                "Carried " + plural(merge.carried, "synced file", "synced files") + " into \(target)."
            )
        }
        if let stash = merge.stash {
            lines.append(
                "\(target)'s own uncommitted changes could not come back and stay in stash \(stash.prefix(7))."
            )
        }
        lines += Self.notCarriedAdvice(merge)
        if merge.deleted {
            lines.append("Deleted \(name) with its branch.")
        } else if merge.deleteUnknown {
            lines.append(
                "Whether \(name) was deleted is unknown: Drakkar's host did not say. Check it with list_workspaces."
            )
        } else if let kept = merge.kept, !merge.deletesAfterTurn {
            lines.append("\(name) was kept, not deleted: \(kept)")
        }
        return lines.joined(separator: "\n")
    }

    /// What resolves the conflicts of a merge that did not run.
    private static func conflictAdvice(_ merge: AgentMerge, files: [ConflictFile], withUncommitted: Bool) -> [String] {
        let target = merge.target
        let folder = WorkspaceEnvironment.path(of: merge.folder)
        if withUncommitted {
            return [
                "Only uncommitted changes in \(target) are in the way. Ask the user to commit or put them aside, "
                    + "then call merge_workspace again."
            ]
        }
        var lines: [String] = []
        let agentFiles = files.filter(\.isAgentFile).map(\.path)
        if files.contains(where: { !$0.isAgentFile }) {
            lines.append(
                "To resolve: in \(folder), merge \(target) into the workspace's branch, resolve the conflicts keeping "
                    + "the intent of both sides, run the tests, commit, then call merge_workspace again."
            )
            if !agentFiles.isEmpty {
                lines.append(
                    "The synced files conflict too; once the code merges cleanly, the next call writes \(target)'s "
                        + "lines into them between conflict markers."
                )
            }
            return lines
        }
        lines += Self.markerAdvice(merge)
        let unjoined = agentFiles.filter { !merge.markers.contains($0) }
        if !unjoined.isEmpty {
            lines.append(AgentFileWording.notJoinable(unjoined))
        }
        return lines
    }

    /// The agent files a merge left uncarried, and what settles them.
    private static func notCarriedAdvice(_ merge: AgentMerge) -> [String] {
        guard !merge.notCarried.isEmpty else { return [] }
        let reasons = merge.notCarried.map { AgentFileWording.notCarriedLine($0, base: merge.target) }
        var lines = ["Synced files not carried into \(merge.target): " + reasons.joined(separator: "; ") + "."]
        lines += Self.markerAdvice(merge)
        let unjoined = merge.notCarried.map(\.path).filter { !merge.markers.contains($0) }
        if !unjoined.isEmpty {
            lines.append(
                "The user settles " + unjoined.joined(separator: ", ") + " in Drakkar's Review, under SYNCED FILES."
            )
        }
        return lines
    }

    /// Where Drakkar wrote conflict markers and what to do with them.
    private static func markerAdvice(_ merge: AgentMerge) -> [String] {
        guard !merge.markers.isEmpty else { return [] }
        let paths = merge.markers.map { WorkspaceEnvironment.path(of: merge.folder.appending(path: $0)) }
        let carries = merge.outcome == .alreadyMerged || merge.outcome.isMerged
        let then = "call merge_workspace again to " + (carries ? "carry them." : "merge.")
        return [AgentFileWording.settleMarkers(target: merge.target, paths: paths, then: then)]
    }
}

extension AgentDelete {
    /// True when nothing went and nothing waits for the turn's end: the answer is an error.
    package var isError: Bool {
        switch outcome {
        case .deleted, .deletesAfterTurn: false
        case .refused, .unknown: true
        }
    }

    /// Why `name`, which is no workspace Drakkar made, is not deleted by `delete_workspace`.
    package static func notWorkspace(_ name: String) -> String {
        "\(name) is not a workspace: only workspaces are deleted here."
    }

    /// Why an agent's merge or Delete waits while Review runs another one.
    package static let reviewBusy = "Review is running another merge, push or delete. Try again when it is done."

    /// Why a workspace is not merged or deleted while a merge or removal of it runs.
    package static let beingFinished = "It is being merged or removed right now. Try again when that is done."

    /// Why an agent's merge or Delete does not run before the Mac's Review is ready.
    package static let reviewNotReady = "Drakkar's Review is not ready yet. Try again in a few seconds."

    /// Why an agent's merge or Delete leaves `name` alone while a Review dialog about it, `Merge`, `Conflicts` or
    /// `Delete`, is open.
    package static func openDialog(_ name: String, _ dialog: String) -> String {
        "\(name) is open in Review's \(dialog) dialog."
    }

    /// Why `name`, gone from the window's list meanwhile, is not deleted.
    package static func gone(_ name: String) -> String {
        "\(name) is gone."
    }

    /// What runs in a workspace that keeps `delete_workspace` from it.
    package enum Running: Sendable, Hashable {
        case creation
        case removal
        case fullSetup
        /// A setup or a teardown.
        case command
    }

    /// Why workspace `name` is not deleted while `running` runs there.
    package static func refusal(of name: String, while running: Running) -> String {
        switch running {
        case .creation: "\(name) is still being created."
        case .removal: "\(name) is being deleted already."
        case .fullSetup: "\(name)'s full setup is running. Try again once it ends."
        case .command: "\(name)'s setup or teardown is running. Try again once it ends."
        }
    }

    /// A program a Delete stopped first, as answers and dialogs name it: `ugrep (pid 812)`.
    package static func label(of name: String, pid: Int32) -> String {
        "\(name) (pid \(pid))"
    }

    /// What the answer of a Delete that did not run adds of the programs it stopped first; empty when none.
    package var stoppedFirst: String {
        guard !stopped.isEmpty else { return "" }
        return " What agents left running there was stopped first: " + stopped.joined(separator: ", ") + "."
    }

    /// The answer to `delete_workspace`.
    package func answer(undo: Duration) -> String {
        let deletion = self
        let name = deletion.workspace
        let branch = deletion.keptBranch.map { " Its branch \($0) stays, as Drakkar's settings say." } ?? ""
        let with = deletion.keptBranch == nil ? " with its branch" : ""
        switch deletion.outcome {
        case .refused(let reason):
            return "Not deleted: \(reason)"
        case .unknown:
            return "Whether \(name) was deleted is unknown: Drakkar's host did not say. Check it with list_workspaces."
        case .deletesAfterTurn:
            return "\(name) is deleted\(with) when this turn ends.\(branch)"
        case .deleted:
            let minutes = Int(undo.components.seconds / 60)
            var lines = [
                "Deleted \(name)\(with); the user can undo it in Drakkar for "
                    + plural(minutes, "minute", "minutes") + ".\(branch)"
            ]
            if !deletion.stopped.isEmpty {
                lines.append(
                    "Stopped what agents left running in it: " + deletion.stopped.joined(separator: ", ") + "."
                )
            }
            if !deletion.stillRunning.isEmpty {
                lines.append(
                    "Did not stop, and runs on in Drakkar's trash: " + deletion.stillRunning.joined(separator: ", ")
                        + "."
                )
            }
            return lines.joined(separator: "\n")
        }
    }
}

extension AgentGroupDelete {
    /// Why a workspace of several repositories is not deleted while a project is being added to it.
    package static let addingProject = "A project is being added to it. Try again once that is done."

    /// Why workspace `name` of several repositories is not deleted while `running` runs in it or its projects.
    package static func refusal(of name: String, while running: AgentDelete.Running) -> String {
        switch running {
        case .creation, .removal: AgentDelete.refusal(of: name, while: running)
        case .fullSetup, .command: "A setup or teardown is running in \(name). Try again once it ends."
        }
    }

    /// True when nothing went, or only some projects did, and nothing waits for the turn's end: the answer is an error.
    package var isError: Bool {
        switch outcome {
        case .deleted, .deletesAfterTurn: false
        case .partly, .refused, .unknown: true
        }
    }

    /// The answer to `delete_workspace` for a workspace of several repositories, project by project.
    package func answer(undo: Duration) -> String {
        let deletion = self
        let name = deletion.workspace
        let branch =
            deletion.keptBranch.map { " Its branch \($0) stays in each project, as Drakkar's settings say." }
            ?? ""
        let with = deletion.keptBranch == nil ? " with its branch" : ""
        let minutes = Int(undo.components.seconds / 60)
        let undoLine = "the user can undo it in Drakkar for " + plural(minutes, "minute", "minutes") + "."
        let deleted = WorkspaceTaskArguments.list(deletion.deleted)
        switch deletion.outcome {
        case .refused(let reason):
            return "Not deleted: \(reason)"
        case .unknown:
            return "Whether \(name) was deleted is unknown: Drakkar's host did not say. Check it with list_workspaces."
        case .deleted:
            return "Deleted \(name)\(with) in each of its projects, \(deleted); \(undoLine)\(branch)"
        case .deletesAfterTurn:
            return "\(name) is deleted\(with) in each of its projects when this turn ends.\(branch)"
        case .partly(let reason):
            return "Deleted \(name) in \(deleted) only; it stays with "
                + WorkspaceTaskArguments.list(deletion.kept) + ": \(reason)\nFor what went, \(undoLine)"
        }
    }
}

/// `1 minute`, `2 minutes`.
private func plural(_ count: Int, _ one: String, _ many: String) -> String {
    "\(count) \(count == 1 ? one : many)"
}
