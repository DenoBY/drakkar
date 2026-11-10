import DrakkarModel
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// `merge_workspace`: Review's Merge of one workspace of the caller's project, for an agent the user
    /// asked to merge.
    ///
    /// An agent in a workspace merges its own and its child workspaces; the main checkout's agent merges any
    /// workspace of the project. The answer is plain sentences the agent can act on; the user sees Review's
    /// notices.
    func mergeWorkspace(_ arguments: [String: JSONValue], for info: AgentInfo, agentID: String) async -> MCPToolResult {
        let workspace: WorkspaceModel
        switch target(of: arguments, for: info, to: .merge) {
        case .workspace(let found): workspace = found
        case .refused(let error): return error
        }
        guard let review = app?.reviews?.presentedStore(for: info.project) ?? info.project.review else {
            return .error("Drakkar's Review is not ready yet. Try again in a few seconds.")
        }
        // Its projects merge together, each into its own target: one repository's Merge would take the root's alone.
        if info.project.workspaceGroup(of: workspace) != nil {
            return await mergeGroup(workspace, in: review, arguments: arguments, agentID: agentID)
        }
        return await merge(workspace, in: review, arguments: arguments, agentID: agentID)
    }

    /// Merges the workspace of several repositories found and allowed for `merge_workspace`, project by project.
    private func mergeGroup(
        _ workspace: WorkspaceModel,
        in review: ReviewStore,
        arguments: [String: JSONValue],
        agentID: String
    ) async -> MCPToolResult {
        let title: String?
        switch ChildMergeMessage.title(from: arguments["title"]) {
        case .success(let read): title = read
        case .failure(let problem): return .error(problem.message)
        }
        let result = await review.mergeGroupForAgent(
            workspace,
            deleteAfter: arguments["delete"]?.boolValue ?? false,
            title: title,
            caller: agentID
        )
        return MCPToolResult(text: result.answer, isError: !result.isMerged)
    }

    /// What `merge_workspace` or `delete_workspace` does to a workspace, as its errors name it.
    enum WorkspaceAction {
        case merge, delete, addProject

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
        var mainRefusal: String {
            switch self {
            case .merge: "main is the project's main checkout: it has nothing to merge into. Name a workspace."
            case .delete: "main is the project's main checkout: it cannot be deleted. Name a workspace."
            case .addProject: "main is the project's main checkout: it has every project already. Name a workspace."
            }
        }
    }

    /// The workspace a call names, or the error when there is none or the caller may not act on it.
    enum ToolTarget {
        case workspace(WorkspaceModel)
        case refused(MCPToolResult)
    }

    /// Finds the workspace `arguments` name, the caller's own when they name none, and checks that the
    /// caller may `action` it: an agent in a workspace its own and its child workspaces, the main checkout's
    /// agent any workspace of the project.
    func target(of arguments: [String: JSONValue], for info: AgentInfo, to action: WorkspaceAction) -> ToolTarget {
        let project = info.project
        let name = arguments["workspace"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
        let workspace: WorkspaceModel
        if name.isEmpty {
            guard !info.workspace.isMain else {
                return .refused(
                    .error(
                        "`workspace` is required in the main checkout: a workspace's name as list_workspaces gives it."
                    )
                )
            }
            workspace = info.workspace
        } else {
            switch lookUp(name, in: project) {
            case .found(let found): workspace = found
            case .ambiguous(let named): return .refused(.error(Self.ambiguity(of: name, among: named, in: project)))
            case .missing: return .refused(.error(Self.notFound(name, in: project)))
            }
        }
        guard !workspace.isMain else { return .refused(.error(action.mainRefusal)) }
        // A workspace's agent acts on itself and the children that merge into it.
        guard
            info.workspace.isMain || workspace === info.workspace
                || project.mergeParent(of: workspace) === info.workspace
        else {
            return .refused(
                .error(
                    "Only the agent in the main checkout \(action.verbs) other workspaces; from \(info.workspaceName) "
                        + "you may \(action.verb) only \(info.workspaceName) itself and its child workspaces."
                )
            )
        }
        return .workspace(workspace)
    }

    /// Merges the workspace found and allowed for `merge_workspace` as its other arguments ask.
    private func merge(
        _ workspace: WorkspaceModel,
        in review: ReviewStore,
        arguments: [String: JSONValue],
        agentID: String
    ) async -> MCPToolResult {
        let deleteAfter = arguments["delete"]?.boolValue ?? false
        let title: String?
        switch ChildMergeMessage.title(from: arguments["title"]) {
        case .success(let read): title = read
        case .failure(let problem): return .error(problem.message)
        }
        let merge = await review.mergeForAgent(
            workspace,
            deleteAfter: deleteAfter,
            title: title,
            caller: agentID
        )
        let isError: Bool =
            switch merge.outcome {
            case .merged, .alreadyMerged: false
            case .conflict, .refused, .unknown: true
            }
        return MCPToolResult(text: Self.text(of: merge), isError: isError)
    }

    /// The answer to `merge_workspace`: what happened, then what the agent can do next.
    static func text(of merge: AgentMerge) -> String {
        let name = merge.workspace
        let minutes = Int(TrashKeeper.undoWindow.components.seconds / 60)
        let goes =
            " Drakkar deletes it on its own once its agents stop working; Undo for "
            + ReviewNaming.plural(minutes, "minute", "minutes") + "."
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
            lines += conflictAdvice(merge, files: files, withUncommitted: withUncommitted)
            return lines.joined(separator: "\n")
        case .merged(let commits, let files):
            lines.append(
                "Merged \(name) into \(target): " + ReviewNaming.plural(commits, "commit", "commits") + ", "
                    + ReviewNaming.plural(files, "file", "files") + "."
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
                "Carried " + ReviewNaming.plural(merge.carried, "synced file", "synced files") + " into \(target)."
            )
        }
        if let stash = merge.stash {
            lines.append(
                "\(target)'s own uncommitted changes could not come back and stay in stash \(stash.prefix(7))."
            )
        }
        lines += notCarriedAdvice(merge)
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
        lines += markerAdvice(merge)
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
        lines += markerAdvice(merge)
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
        let carries = merge.outcome == .alreadyMerged || isMerged(merge)
        let then = "call merge_workspace again to " + (carries ? "carry them." : "merge.")
        return [AgentFileWording.settleMarkers(target: merge.target, paths: paths, then: then)]
    }

    private static func isMerged(_ merge: AgentMerge) -> Bool {
        if case .merged = merge.outcome { return true }
        return false
    }
}
