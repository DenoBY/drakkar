import DrakkarCore
import DrakkarServices
import Foundation

/// What the hooks told about subagents and sessions this run.
///
/// A copy the `worktree-create` hook made may be removed only when its subagent cannot work in it
/// any more. The hook runs before `SubagentStart` reaches Drakkar, so a copy whose subagent Drakkar
/// has not heard of counts as working while the session that asked for it is alive.
///
/// A subagent's copy is named after its agent (`agent-<id>`); a workflow agent's (`wf_<run>-<n>`) is
/// not, so the first `SubagentStart` whose `cwd` is such a folder names its agent. Later ones there
/// are that agent's own subagents.
struct SubagentActivity {
    /// Subagents that started or reported and have not stopped, by `agent_id`.
    private(set) var running: Set<String> = []
    /// Subagents that stopped, by `agent_id`.
    private(set) var stopped: Set<String> = []
    /// Sessions that ended and have not started again.
    private(set) var endedSessions: Set<String> = []
    /// Workflow agents by the normalized path of the copy they started in.
    private(set) var workflowAgents: [String: String] = [:]

    /// Takes what one hook event says.
    mutating func record(_ event: HookEvent) {
        switch event.name {
        case .subagentStart:
            if let id = event.subagentID {
                running.insert(id)
                stopped.remove(id)
                claimWorkflowCopy(at: event.cwd, for: id)
            }
        case .subagentStop:
            if let id = event.subagentID {
                running.remove(id)
                stopped.insert(id)
            }
        case .sessionStart:
            endedSessions.remove(event.sessionID)
        case .sessionEnd:
            endedSessions.insert(event.sessionID)
        case .postToolUse where event.toolStatus == "completed" && event.toolAgentID != nil:
            // The `Agent` call returned its subagent's answer: the subagent is done, even when its
            // `SubagentStop` got lost.
            if let id = event.toolAgentID {
                running.remove(id)
                stopped.insert(id)
            }
        default:
            // A late event of a stopped subagent must not bring it back.
            if let id = event.subagentID, !stopped.contains(id) { running.insert(id) }
        }
    }

    /// Ties a workflow agent's copy at `cwd` to the subagent `id` that started there, unless one did first.
    private mutating func claimWorkflowCopy(at cwd: URL?, for id: String) {
        guard let cwd, SubagentCopy.isWorkflowName(cwd.lastPathComponent) else { return }
        let key = PathKey.normalized(cwd)
        if workflowAgents[key] == nil { workflowAgents[key] = id }
    }

    /// The subagent the copy at `path` with `marker` was made for, when known.
    func agentID(of marker: DrakkarWorktreeMarker, at path: URL) -> String? {
        if let id = SubagentCopy.agentID(name: marker.agentName) { return id }
        guard SubagentCopy.isWorkflowName(marker.agentName) else { return nil }
        return workflowAgents[PathKey.normalized(path)]
    }

    /// Returns whether the agent that asked for the copy at `path` with `marker` may still work in it.
    ///
    /// - Parameters:
    ///   - marker: The copy's marker.
    ///   - path: The copy's folder.
    ///   - liveSessions: Sessions of the `claude` processes running in Drakkar's panes.
    /// - Returns: False only when its subagent stopped, or its session is over.
    func mayWork(in marker: DrakkarWorktreeMarker, at path: URL, liveSessions: Set<String>) -> Bool {
        if let id = agentID(of: marker, at: path) {
            if running.contains(id) { return true }
            if stopped.contains(id) { return false }
        }
        guard let session = marker.sessionID, !endedSessions.contains(session) else { return false }
        return liveSessions.contains(session)
    }
}

extension AppStore {
    /// Sessions of the `claude` processes running in panes now.
    var liveClaudeSessions: Set<String> {
        var sessions = Set<String>()
        for project in projects {
            for pane in project.tabs.flatMap(\.orderedPanes) where pane.kind == .claude && pane.exit == nil {
                if let session = pane.sessionID { sessions.insert(session) }
            }
        }
        return sessions
    }

    /// Follows subagents through one hook event and checks the copies it may have freed: the
    /// subagent's own after `SubagentStop`, the one an `Agent` call names in its `PostToolUse`, every
    /// one after `SessionEnd`.
    ///
    /// A copy an `Agent` call names that no project lists yet is found by the refresh this asks for,
    /// whose counts check it.
    func followSubagentCopies(_ event: HookEvent) {
        subagentActivity.record(event)
        let matches: (WorkspaceModel, DrakkarWorktreeMarker) -> Bool
        switch event.name {
        case .subagentStop:
            guard let id = event.subagentID else { return }
            let activity = subagentActivity
            matches = { copy, marker in activity.agentID(of: marker, at: copy.path) == id }
        case .postToolUse where event.toolName == "Agent" || event.toolName == "Task":
            guard let path = event.toolWorktreePath else { return }
            let key = PathKey.normalized(path)
            matches = { copy, _ in PathKey.normalized(copy.path) == key }
        case .sessionEnd:
            matches = { _, _ in true }
        default:
            return
        }
        var found = false
        for project in projects {
            let copies = project.subagentCopies().filter { matches($0.copy, $0.marker) }.map(\.copy)
            found = found || !copies.isEmpty
            project.scheduleSubagentCopyChecks(of: copies)
        }
        // Most subagents run without a copy: only a named one is worth a refresh.
        if !found, event.toolWorktreePath != nil, let agentID = event.agentID {
            place(ofAgent: agentID)?.project.scheduleRefresh()
        }
    }
}

extension ProjectStore {
    // MARK: - Subagents' copies

    /// The agents' copies the `worktree-create` hook made, with their markers.
    func subagentCopies() -> [(copy: WorkspaceModel, marker: DrakkarWorktreeMarker)] {
        agentWorktrees.values.joined().compactMap { copy in
            subagentMarker(of: copy).map { (copy, $0) }
        }
    }

    /// The marker of a subagent's copy as last read; `nil` for any other copy.
    private func subagentMarker(of copy: WorkspaceModel) -> DrakkarWorktreeMarker? {
        guard case .agent = copy.kind, let entry = inventoryEntry(of: copy),
            let marker = entry.marker, marker.createdBy == .subagent
        else { return nil }
        return marker
    }

    private func inventoryEntry(of copy: WorkspaceModel) -> ClassifiedWorktree? {
        let key = PathKey.normalized(copy.path)
        return inventory?.entries.first { PathKey.normalized($0.worktree.path) == key }
    }

    /// Checks soon whether `copies` hold anything, and removes those that do not and whose agent
    /// cannot work in them any more.
    ///
    /// A clean copy whose commits are all in its parent's branch loses nothing: it goes without the
    /// trash and Undo, with `git worktree remove` without `--force` and its branch with `-d` (SEC-5's
    /// exception to GIT-3). A copy with work stays an `unmerged` row until its branch is merged.
    func scheduleSubagentCopyChecks(of copies: [WorkspaceModel]) {
        guard let app else { return }
        let live = app.liveClaudeSessions
        let keys = copies.compactMap { copy -> String? in
            guard let marker = subagentMarker(of: copy),
                !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: live)
            else { return nil }
            return PathKey.normalized(copy.path)
        }
        guard !keys.isEmpty else { return }
        pendingSubagentChecks.formUnion(keys)
        guard subagentCheckTask == nil else { return }
        subagentCheckTask = Task { [weak self] in
            while let self, !self.pendingSubagentChecks.isEmpty {
                let keys = self.pendingSubagentChecks
                self.pendingSubagentChecks = []
                for key in keys {
                    // Re-check after await: an earlier check may have removed it.
                    guard
                        let copy = self.agentWorktrees.values.joined().first(where: {
                            PathKey.normalized($0.path) == key
                        })
                    else { continue }
                    await self.removeIfClean(copy)
                }
            }
            self?.subagentCheckTask = nil
        }
    }

    /// Removes a subagent's copy that holds nothing its parent lacks, when nothing uses it.
    private func removeIfClean(_ copy: WorkspaceModel) async {
        guard let app, copy.availability == .present, tabs(for: copy).isEmpty, let marker = subagentMarker(of: copy),
            let entry = inventoryEntry(of: copy),
            !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: app.liveClaudeSessions)
        else { return }
        let git = services.git
        let parent = marker.parent.map { URL(filePath: $0, directoryHint: .isDirectory) }
        do {
            let inside = inventory.map { nested(in: $0, of: copy.path) } ?? []
            let status = try await git.status(in: copy.path).excluding(nested: inside)
            guard let head = status.head else { return }
            var beyond: Int?
            if head != marker.base {
                let parentRef = parent.map(countBase(of:)) ?? main.branch ?? "HEAD"
                beyond = try await git.commitCount("\(parentRef)..\(head)", in: project.root)
            }
            guard
                SubagentCopy.isRemovable(
                    uncommitted: status.changes.count,
                    head: head,
                    base: marker.base,
                    commitsBeyondParent: beyond
                )
            else { return }
            let busy = await services.occupancy.busyReasons(of: [entry]).values.joined()
            // Re-check after await: the subagent, a tab or a process may have come back to the copy,
            // or it may be gone. `worktree remove` without `--force` still refuses new changes, and
            // `branch -d` new commits.
            guard busy.isEmpty, agentWorktrees.values.joined().contains(where: { $0 === copy }),
                tabs(for: copy).isEmpty, subagentMarker(of: copy) == marker,
                !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: app.liveClaudeSessions)
            else { return }
            try await git.removeWorktree(at: copy.path, force: .none, in: project.root)
        } catch {
            Self.log.error("Removing a subagent's copy failed: \(String(describing: error), privacy: .private)")
            return
        }
        Self.log.info("Removed a subagent's clean copy \(copy.path.path(percentEncoded: false), privacy: .private)")
        if let branch = copy.branch {
            let repository = parent.flatMap { services.files.kind(of: $0) == .folder ? $0 : nil } ?? project.root
            do {
                // From the parent: `-d` then asks whether the parent's branch holds it.
                try await git.deleteBranch(branch, force: false, in: repository)
            } catch {
                Self.log.info(
                    "Kept the branch of a removed subagent's copy: \(String(describing: error), privacy: .private)"
                )
            }
        }
        scheduleRefresh()
    }
}
