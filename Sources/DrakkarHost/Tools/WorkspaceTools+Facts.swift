import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorkspaceTools {
    /// What one call of `list_workspaces` or `workspace_status` reads once: what this Mac's window shows, what runs and
    /// the last runs.
    struct Shown {
        /// What this Mac's window shows of the project's workspaces; `nil` for the agent's own call to `/mcp`.
        var rows: WorkspaceRowsFacts?
        var now: RunningNow
        var runs: WorkspaceRuns
    }

    func shown(_ rows: WorkspaceRowsFacts?, on engine: isolated some WorkspaceToolsEngine) async -> Shown {
        Shown(rows: rows, now: await engine.runningNow(), runs: await engine.runLog.load())
    }

    /// What the engine knows of a workspace: branch, task, who made it, its agent and when its usage limit starts over,
    /// commits, changes, setup and full setup, whether it is merged and, once its work ended, its agent's last report;
    /// shown to the agent that created the workspace, the report counts as given to it.
    ///
    /// What this Mac's window shows of a workspace it lists goes first: what its row says, the agents of its tabs, its
    /// setup strips and Review's merged mark.
    func facts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        for agentID: String,
        shown: Shown,
        withDiff: Bool = false,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> [String: JSONValue] {
        let row = shown.rows?.row(at: workspace.key)
        let status: AgentStatus? =
            if let row { row.agent } else { agentStatus(in: workspace, of: project, on: engine) }
        let agent = WorkspaceToolFacts.agentState(status)
        var object: [String: JSONValue] = [
            "workspace": .string(workspace.name),
            "path": .string(WorkspaceEnvironment.path(of: workspace.path)),
            "created_by": .string(workspace.createdBy.rawValue),
            "agent": .string(agent),
            "agent_status": .string(row?.note ?? agent),
        ]
        let detail = if let row { row.agentDetail } else { agentDetail(in: workspace, of: project, on: engine) }
        if let detail, !detail.isEmpty { object["agent_detail"] = .string(detail) }
        if let address = engine.sessionAddress(
            among: agentsToMessage(in: workspace, of: project, from: agentID, on: engine),
            from: agentID
        ) {
            object.merge(WorkspaceToolFacts.session(address)) { _, session in session }
        }
        object.merge(setupFacts(of: workspace, row: row, shown: shown, on: engine)) { _, setup in setup }
        if let branch = workspace.branch { object["branch"] = .string(branch) }
        if let task = workspace.task { object["task"] = .string(task) }
        if let ports = workspace.ports { object["ports"] = .string(ports.label) }
        if let resetsAt = status?.limitResetsAt { object["resets_at"] = WorkspaceToolFacts.time(resetsAt) }
        let read = await gitFacts(of: workspace, in: project, withDiff: withDiff, on: engine)
        object.merge(read.object) { _, read in read }
        object["merged"] = .bool(row?.merged ?? read.merged)
        if let changes = read.changes {
            object["diff"] = .string(
                WorkspaceToolFacts.diff(
                    files: changes.count,
                    additions: changes.reduce(0) { $0 + ($1.additions ?? 0) },
                    deletions: changes.reduce(0) { $0 + ($1.deletions ?? 0) }
                )
            )
        }
        // Last: only a workspace an agent created has reports.
        if workspace.createdBy == .agent,
            let report = engine.readReport(
                ofWorkspace: workspace.path.path(percentEncoded: false),
                by: agentID
            )
        {
            object["result"] = WorkspaceToolFacts.result(report)
        }
        return object
    }

    /// What git reads of a workspace for `list_workspaces` and `workspace_status`.
    private struct GitFacts {
        /// Its commits ahead, uncommitted files and projects, as the answers write them.
        var object: [String: JSONValue] = [:]
        var merged = false
        /// Its changes, read only for `workspace_status`.
        var changes: [DiffStat]?
    }

    /// Reads the counts of `workspace`, of each of its projects in a folder or a workspace of several repositories,
    /// whether it is merged and, with `withDiff`, its changes: a group's and a folder's are their projects' together.
    private func gitFacts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        withDiff: Bool,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> GitFacts {
        var read = GitFacts()
        if let roots = project.rootProjects, workspace.isMain {
            let projects = await mainProjectCounts(roots, withDiff: withDiff, on: engine)
            read.object["projects"] = .array(projects.map(\.json))
            if withDiff { read.changes = projects.compactMap(\.changes).flatMap(\.self) }
            guard project.rootIsRepository else { return read }
            if let uncommitted = await counts(of: workspace, in: project, on: engine).uncommitted {
                read.object["uncommitted_files"] = .number(Double(uncommitted))
            }
        } else if let group = workspace.group {
            let projects = await groupCounts(of: group, withDiff: withDiff, on: engine)
            read.object["projects"] = .array(projects.map(\.json))
            read.merged = !projects.isEmpty && projects.allSatisfy(\.merged)
            if withDiff { read.changes = projects.compactMap(\.changes).flatMap(\.self) }
        } else {
            let counts = await counts(of: workspace, in: project, on: engine)
            if !workspace.isMain, let ahead = counts.ahead { read.object["commits_ahead"] = .number(Double(ahead)) }
            if let uncommitted = counts.uncommitted { read.object["uncommitted_files"] = .number(Double(uncommitted)) }
            read.merged = counts.merged
            if withDiff { read.changes = await diff(of: workspace, in: project, on: engine) }
        }
        return read
    }

    /// `setup`, `setup_error` and `full_setup` of `workspace`: as the window's row shows them, else by what waits for
    /// the user and runs now and by the last runs, a workspace of several repositories by its projects'.
    private func setupFacts(
        of workspace: ToolWorkspace,
        row: WorkspaceRowsFacts.Row?,
        shown: Shown,
        on engine: isolated some WorkspaceToolsEngine
    ) -> [String: JSONValue] {
        var object: [String: JSONValue] = [:]
        if let row {
            object["setup"] = .string(row.setup.rawValue)
            if let error = row.setupError { object["setup_error"] = .string(error) }
            if let full = row.fullSetup { object["full_setup"] = .string(full.rawValue) }
            return object
        }
        let keys = workspace.group.map { $0.members.map { PathKey.normalized($0.worktree) } } ?? [workspace.key]
        let ended = keys.compactMap { shown.runs.workspaces[$0]?.setup }
        let worst = Self.worstEnd.lazy.compactMap { setup in
            ended.first { WorkspaceToolFacts.Setup(endOf: $0) == setup }.map { (setup, $0) }
        }.first
        let running = engine.runningSetups()
        let setup: WorkspaceToolFacts.Setup =
            if keys.contains(where: { engine.waitingStarts[$0] != nil })
                || engine.waitingStarts[workspace.key] != nil
            {
                .waitingForApproval
            } else if keys.contains(where: { running[$0]?.isFull == false }) {
                .running
            } else {
                worst?.0 ?? .ok
            }
        object["setup"] = .string(setup.rawValue)
        if setup == .failed, let run = worst?.1 {
            object["setup_error"] = .string(WorkspaceToolFacts.lastLines(of: run.output))
        }
        let full: WorkspaceToolFacts.FullSetup? =
            shown.now.byPath[workspace.key] == .fullSetup
            ? .running
            : shown.runs.workspaces[workspace.key]?.fullSetup.flatMap(WorkspaceToolFacts.FullSetup.init(endOf:))
        if let full { object["full_setup"] = .string(full.rawValue) }
        return object
    }

    /// How the last setups of a workspace's projects ended, the one that tells the most first.
    private static let worstEnd: [WorkspaceToolFacts.Setup] = [.failed, .stopped, .skipped, .ok]

    /// The status the agents placed in the workspace's folders roll up to; `nil` when none of them runs.
    private func agentStatus(
        in workspace: ToolWorkspace,
        of project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    )
        -> AgentStatus?
    {
        let turns = runningTurns(in: workspace, of: project, on: engine)
        return turns.isEmpty ? nil : AgentStatus.rollup(turns.map(\.displayStatus))
    }

    /// What the agent placed in the workspace whose status the others roll up to asks while it needs the user, else
    /// what it does; `nil` when none runs or it tells nothing.
    private func agentDetail(
        in workspace: ToolWorkspace,
        of project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    )
        -> String?
    {
        let turns = runningTurns(in: workspace, of: project, on: engine)
        let worst = AgentStatus.rollup(turns.map(\.displayStatus))
        guard let turn = turns.first(where: { $0.displayStatus.category == worst.category }) else { return nil }
        return turn.displayStatus == .needsYou ? turn.ask?.line : turn.statusDetail
    }

    /// The turns of the agents placed in the workspace's folders, by their panes; none when none of them runs: an agent
    /// that exited with code 0 shows an idle dot, yet nothing runs.
    private func runningTurns(
        in workspace: ToolWorkspace,
        of project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    )
        -> [AgentTurn]
    {
        runningAgents(in: workspace, of: project, on: engine).map(\.turn)
    }

    private func agentsToMessage(
        in workspace: ToolWorkspace,
        of project: ToolProject,
        from sender: String,
        on engine: isolated some WorkspaceToolsEngine
    ) -> [String] {
        let placed = runningAgents(in: workspace, of: project, on: engine).map(\.agentID)
        guard let place = engine.toolPlace(of: sender) else { return workspace.isMain ? [] : placed }
        let own = project.workspace(holding: URL(filePath: place.folder, directoryHint: .isDirectory))
        guard own.key != workspace.key else { return [] }
        // The conversations of the folder that made the sender's workspace, and of the main checkout, are the user's:
        // only its creator among them is the sender's to message.
        let isParent = own.createdBy == .agent && !own.isMain && project.parent(of: own).key == workspace.key
        guard isParent || workspace.isMain else { return placed }
        let creator = engine.creator(ofWorkspace: own.key)
        return placed.filter { $0 == creator }
    }

    private func runningAgents(
        in workspace: ToolWorkspace,
        of project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    )
        -> [(agentID: String, turn: AgentTurn)]
    {
        let root = PathKey.normalized(project.root)
        let places = engine.places.all().sorted { $0.key < $1.key }
        let placed: [(agentID: String, turn: AgentTurn)] = places.compactMap { agentID, place in
            let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
            guard PathKey.normalized(place.project) == root,
                project.workspace(holding: folder).key == workspace.key, let entry = engine.turnEntry(of: agentID),
                entry.isAgentPane
            else { return nil }
            return (agentID, entry.turn)
        }
        return placed.contains { $0.turn.exit == nil } ? placed : []
    }

    /// What git reads of a worktree: its commits outside where it merges, its uncommitted files, whether it is merged.
    private struct Counts {
        var ahead: Int?
        var uncommitted: Int?
        var merged = false
    }

    /// Reads the counts of a worktree of the project's repository; what git cannot read stays unknown.
    private func counts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async
        -> Counts
    {
        var counts = Counts()
        let nested = project.listed?.nestedByCopy.first { PathKey.normalized($0.key) == workspace.key }?.value ?? []
        if let status = try? await engine.deleter.git.status(in: workspace.path) {
            counts.uncommitted = status.excluding(nested: nested).changes.count
        }
        guard !workspace.isMain, let branch = workspace.branch,
            let target = await mergeTarget(of: workspace, project, on: engine)
        else { return counts }
        let git = engine.deleter.git
        guard let hold = try? await ParentHold.read(of: branch, in: target, root: project.root, git: git) else {
            return counts
        }
        counts.ahead = hold.missing
        // A branch with no commit of its own since it was made holds nothing to merge: it is not merged.
        var ownWork = hold.missing > 0
        if !ownWork {
            ownWork =
                (try? await ParentHold.hasOwnCommits(branch, besides: target, root: project.root, git: git)) == true
        }
        counts.merged = hold.holdsAll && ownWork
        return counts
    }

    /// The branch a worktree of the project merges into, by the window's rule over the worktrees and markers; `nil`
    /// when they cannot be read.
    private func mergeTarget(
        of workspace: ToolWorkspace,
        _ project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async
        -> String?
    {
        guard let layout = project.layout else { return nil }
        let request = WorkspaceDeleteRequest(
            project: project.root,
            layout: layout,
            workspace: workspace.path,
            caller: "",
            told: Self.told(
                name: workspace.name,
                preferences: ProjectPreferences(root: project.root),
                by: engine.macSettings
            )
        )
        return try? await engine.deleter.destination(of: request).target.branch
    }

    /// A worktree's changes: the main checkout's uncommitted ones, another's against where it merges; `nil` when they
    /// cannot be read.
    private func diff(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async
        -> [DiffStat]?
    {
        guard !workspace.isMain else {
            return try? await engine.deleter.git.numstat(.workingTree, paths: [], in: workspace.path)
        }
        guard let target = await mergeTarget(of: workspace, project, on: engine) else { return nil }
        return try? await engine.deleter.git.numstat(.sinceMergeBase(base: target), paths: [], in: workspace.path)
    }

    /// One project of the main checkout of a folder of several repositories, or of a workspace of several, as
    /// `list_workspaces` and `workspace_status` give it.
    private struct ProjectCounts {
        var json: JSONValue
        var merged = false
        /// Its changes, as ``diff(of:in:on:)`` reads them; `nil` when not read.
        var changes: [DiffStat]?
    }

    /// What `list_workspaces` and `workspace_status` say of each project of the main checkout of a folder of several
    /// repositories: its name, branch and uncommitted files, with its uncommitted changes when `withDiff`.
    private func mainProjectCounts(
        _ roots: [WorkspaceToolInstructions.Project],
        withDiff: Bool,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> [ProjectCounts] {
        var counts: [ProjectCounts] = []
        for root in roots {
            var object: [String: JSONValue] = ["project": .string(root.name)]
            if let status = try? await engine.deleter.git.status(in: root.path) {
                if let branch = status.branch { object["branch"] = .string(branch) }
                object["uncommitted_files"] = .number(Double(status.changes.count))
            }
            var project = ProjectCounts(json: .object(object))
            if withDiff {
                project.changes = try? await engine.deleter.git.numstat(.workingTree, paths: [], in: root.path)
            }
            counts.append(project)
        }
        return counts
    }

    /// What `list_workspaces` and `workspace_status` say of each project of a workspace of several repositories: its
    /// name, branch, commits ahead and uncommitted files, with its changes when `withDiff`.
    private func groupCounts(of group: WorkspaceGroup, withDiff: Bool, on engine: isolated some WorkspaceToolsEngine)
        async
        -> [ProjectCounts]
    {
        var counts: [ProjectCounts] = []
        for member in group.members {
            var project = ProjectCounts(
                json: ["project": .string(member.project.lastPathComponent), "branch": .string(group.branch)]
            )
            let memberProject = await ToolProject.read(
                of: AgentWorkspace(project: member.project.path(percentEncoded: false), folder: ""),
                on: engine
            )
            let key = PathKey.normalized(member.worktree)
            if let entry = memberProject.listed?.entries.first(where: { PathKey.normalized($0.worktree.path) == key }) {
                let worktree = ToolWorkspace(
                    name: group.name,
                    path: entry.worktree.path,
                    isMain: false,
                    branch: entry.worktree.branch,
                    entry: entry
                )
                var object: [String: JSONValue] = [
                    "project": .string(member.project.lastPathComponent),
                    "branch": .string(entry.worktree.branch ?? group.branch),
                ]
                let read = await self.counts(of: worktree, in: memberProject, on: engine)
                if let ahead = read.ahead { object["commits_ahead"] = .number(Double(ahead)) }
                if let uncommitted = read.uncommitted { object["uncommitted_files"] = .number(Double(uncommitted)) }
                project.json = .object(object)
                project.merged = read.merged
                if withDiff { project.changes = await diff(of: worktree, in: memberProject, on: engine) }
            }
            counts.append(project)
        }
        return counts
    }

    /// What a Delete or a check of a workspace is told when no client tells it: its name, the project's preferences
    /// and the branch as Settings say by default.
    static func told(name: String, preferences: ProjectPreferences, by mac: MacAgentSettings?) -> DeleteTold {
        DeleteTold(
            name: name,
            toolName: name,
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: preferences,
            branchChoice: mac?.deletedWorkspaceBranch ?? .ifMerged
        )
    }
}
