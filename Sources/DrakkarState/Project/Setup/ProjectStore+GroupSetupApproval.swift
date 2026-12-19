import DrakkarModel
import DrakkarServices
import Foundation

/// A project of a new workspace of several repositories whose commands "Run this setup?" shows.
package struct GroupSetupQuestionProject: Sendable, Hashable {
    /// The project's name, its folder's name.
    package var name: String
    /// The project's main checkout.
    package var root: URL
    /// The commands the question shows for it; Run approves exactly this text.
    package var commands: WorkspaceCommands
    /// Who wrote the commands: the repository's file, an agent, the file they were moved from, or the user
    /// who allowed them on this Mac.
    package var origin: SetupOrigin
    /// Files under `.drakkar/workspace/` that differ from what the user approved last, for "Changed since you
    /// approved".
    package var changedFiles: [String]
}

/// "Run this setup?" for a workspace of several repositories: one question for the commands of every
/// project that the user did not type and neither approved nor skipped as they are now, of a new workspace
/// or of a run whose commands turned out to need asking.
///
/// The folder's store keeps it; its agent starts once the question is answered and the setups ran.
package struct GroupSetupApproval: Sendable, Hashable {
    /// The workspace's folder.
    package var workspace: URL
    /// The agent the workspace was made for.
    package var agent: AgentKind
    /// The projects asked about, in the folder's order.
    package var projects: [GroupSetupQuestionProject]
    /// The projects whose setups run once the question is answered; `nil` for every project of the
    /// workspace, as for a new one.
    package var runs: [String]?
    /// True when the workspace's agent runs already: the answer starts none.
    package var agentRuns = false
    /// True when the machine of the workspace runs its setups and starts its agent itself, once the answer reaches it
    /// with the Mac's settings (`AppStore.followAgentSettings`): the answer only approves or skips here.
    package var startsOnHost = false
}

extension ProjectStore {
    /// The "Run this setup?" of a new workspace of several repositories the window shows: the first in line.
    package var groupSetupApproval: GroupSetupApproval? { groupSetupApprovals.first }

    /// Runs the setups of the projects of a new workspace of several repositories, or asks "Run this setup?"
    /// for those whose commands the user did not type and neither approved nor skipped, then starts its
    /// agent.
    ///
    /// The projects run one after another in the folder's order through
    /// ``runGroupSetup(at:projects:waiter:)``; while the question waits, the workspace's ``groupSetup(at:)``
    /// waits for approval. A project whose commands the user skipped runs nothing. A failed setup holds the
    /// agent behind the Setup failed strip. A trial asks nothing: it runs only what the user allowed.
    ///
    /// - Parameters:
    ///   - model: The workspace's row; one without a record of its projects sets up nothing.
    ///   - request: What the workspace was made for: its agent and whether it is a trial.
    func setUpNewGroup(_ model: WorkspaceModel, request: NewWorkspaceRequest) async {
        guard var group = workspaceGroup(of: model) else { return }
        if !request.setupTrial {
            // Asked of the settings files as they are now, not as last read: a `workspace.json` saved a moment ago
            // changes the commands before its machine told the change. Meanwhile the row reads as setting up, so its
            // creator does not take it, without an agent yet, for one whose agent stopped.
            let key = PathKey.normalized(model.path)
            runningSetups[key] = ""
            for project in groupSetupProjects(of: group) { await project.store.reloadWorkspaceSettings() }
            if runningSetups[key] == "" { runningSetups[key] = nil }
            // Re-check after await: the workspace may have gone, or its record changed, meanwhile.
            guard workspaces.contains(where: { $0 === model }), let fresh = workspaceGroup(of: model) else { return }
            group = fresh
        }
        let projects = groupSetupProjects(of: group)
        let asked = request.setupTrial ? [] : projects.compactMap { question(for: $0.project, of: $0.store) }
        guard asked.isEmpty else {
            groupSetupApprovals.append(
                GroupSetupApproval(workspace: model.path, agent: request.agent, projects: asked)
            )
            groupSetups[PathKey.normalized(model.path)] = GroupSetupState(
                phase: .waitingForApproval,
                projects: projects.filter { $0.store.workspaceSettings().setup != nil }.map(\.project.name),
                failures: []
            )
            return
        }
        let waiter: GroupSetupWaiter = request.setupTrial ? .nobody : .agent(request.agent, runs: false)
        await runNewGroupSetup(at: model.path, waiter: waiter)
    }

    /// Asks "Run this setup?" for those of the projects `names` of the workspace at `folder` whose commands
    /// the user did not type and neither approved nor skipped as they are now; the answer runs the setups of
    /// `runs`, then starts the agent unless `agentRuns`.
    ///
    /// The projects' own stores never ask for a workspace of several repositories: the folder's window shows
    /// only its own questions. A question already waiting for the workspace stays the one asked.
    ///
    /// - Returns: False, with nothing asked, when none of `names` needs asking.
    func askGroupSetup(
        at folder: URL,
        about names: [String],
        runs: [String],
        agent: AgentKind,
        agentRuns: Bool
    ) -> Bool {
        guard let model = workspace(at: folder), let group = workspaceGroup(of: model) else { return false }
        let asked = groupSetupProjects(of: group).filter { names.contains($0.project.name) }.compactMap {
            question(for: $0.project, of: $0.store)
        }
        guard !asked.isEmpty else { return false }
        let key = PathKey.normalized(folder)
        guard !groupSetupApprovals.contains(where: { PathKey.normalized($0.workspace) == key }) else { return true }
        groupSetupApprovals.append(
            GroupSetupApproval(workspace: folder, agent: agent, projects: asked, runs: runs, agentRuns: agentRuns)
        )
        return true
    }

    /// Answers the first "Run this setup?" of a workspace of several repositories with Run: approves the
    /// exact commands it showed in each project's own settings, then runs the setups of the workspace's
    /// projects and starts its agent.
    ///
    /// Another question still waiting for the same commands no longer asks about them. An answer to a
    /// question no longer pending approves nothing, nor does one about a project's commands replaced since it
    /// was asked. Nor does one to a question that changed since it was shown, as when another project joined it:
    /// the question stays, and the dialog shows it anew.
    ///
    /// - Parameter shown: The question as the dialog showed it.
    package func approveGroupSetup(_ shown: GroupSetupApproval) async {
        let key = PathKey.normalized(shown.workspace)
        guard groupSetupApprovals.first(where: { PathKey.normalized($0.workspace) == key }) == shown,
            let question = takeGroupQuestion(at: shown.workspace)
        else { return }
        for project in question.projects {
            let commands = project.commands
            guard let store = projectStore(at: project.root), store.holdsTexts(of: commands) else { continue }
            store.updatePreferences { entry in
                entry.skippedCommands.removeAll { $0 == commands }
                if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
            }
        }
        await settleAnswered(question)
    }

    /// Answers "Run this setup?" of a workspace of several repositories with Skip: the projects it named
    /// run nothing, now and in new workspaces, until their commands change; the others' setups run and
    /// the agent starts.
    ///
    /// An answer to a question no longer pending skips nothing, nor does one to a question that changed since it was
    /// shown, as when another project joined it: the question stays, and the dialog shows it anew.
    ///
    /// - Parameter shown: The question as the dialog showed it.
    package func skipGroupSetup(_ shown: GroupSetupApproval) async {
        let key = PathKey.normalized(shown.workspace)
        guard groupSetupApprovals.first(where: { PathKey.normalized($0.workspace) == key }) == shown,
            let question = takeGroupQuestion(at: shown.workspace)
        else { return }
        for project in question.projects {
            let commands = project.commands
            projectStore(at: project.root)?.updatePreferences { entry in
                if !entry.skippedCommands.contains(commands) { entry.skippedCommands.append(commands) }
            }
        }
        await settleAnswered(question)
    }

    /// Asks "Run this setup?" for the project of a workspace of several repositories whose setup waits on the
    /// machine of this place, which runs the setups and starts the agent once the answer reaches it: one question per
    /// workspace, which each of its waiting projects joins.
    ///
    /// - Parameters:
    ///   - folder: The workspace's folder.
    ///   - root: The project's main checkout.
    ///   - commands: The commands the machine waits to have approved or skipped.
    ///   - origin: Who wrote them.
    func askHostGroupSetup(at folder: URL, project root: URL, commands: WorkspaceCommands, origin: SetupOrigin) {
        let key = PathKey.normalized(folder)
        let rootKey = PathKey.normalized(root)
        guard let project = repository.projects.first(where: { PathKey.normalized($0.path) == rootKey }) else { return }
        let asked = GroupSetupQuestionProject(
            name: project.name,
            root: project.path,
            commands: commands,
            origin: origin,
            changedFiles: projectStore(at: project.path)?.changedFiles(of: commands) ?? []
        )
        if let index = groupSetupApprovals.firstIndex(where: { PathKey.normalized($0.workspace) == key }) {
            guard !groupSetupApprovals[index].projects.contains(where: { PathKey.normalized($0.root) == rootKey })
            else { return }
            groupSetupApprovals[index].projects.append(asked)
            let order = repository.projects.map(\.name)
            groupSetupApprovals[index].projects.sort {
                (order.firstIndex(of: $0.name) ?? order.count) < (order.firstIndex(of: $1.name) ?? order.count)
            }
            return
        }
        var question = GroupSetupApproval(workspace: folder, agent: .defaultAgent, projects: [asked])
        question.startsOnHost = true
        groupSetupApprovals.append(question)
    }

    /// Takes the project at `root` out of the "Run this setup?" of the workspace at `folder` its machine asked.
    ///
    /// Its setup no longer waits there; a question with no project left goes.
    func settleHostGroupSetup(at folder: URL, project root: URL) {
        let key = PathKey.normalized(folder)
        let rootKey = PathKey.normalized(root)
        let next = groupSetupApprovals.compactMap { question -> GroupSetupApproval? in
            guard question.startsOnHost, PathKey.normalized(question.workspace) == key else { return question }
            var question = question
            question.projects.removeAll { PathKey.normalized($0.root) == rootKey }
            return question.projects.isEmpty ? nil : question
        }
        if next != groupSetupApprovals { groupSetupApprovals = next }
    }

    /// Takes the question of the workspace at `folder` out of line, `nil` when none waits.
    private func takeGroupQuestion(at folder: URL) -> GroupSetupApproval? {
        let key = PathKey.normalized(folder)
        guard let index = groupSetupApprovals.firstIndex(where: { PathKey.normalized($0.workspace) == key }) else {
            return nil
        }
        return groupSetupApprovals.remove(at: index)
    }

    /// Runs the workspace of `answered` and every other waiting question the answer settled: each project it
    /// named the user has now approved or skipped leaves it, and one with none left runs too.
    private func settleAnswered(_ answered: GroupSetupApproval) async {
        var settled: [GroupSetupApproval] = []
        groupSetupApprovals = groupSetupApprovals.compactMap { waiting in
            var waiting = waiting
            waiting.projects.removeAll { project in
                guard let store = projectStore(at: project.root) else { return true }
                return question(for: RootProject(name: project.name, path: project.root, isRoot: false), of: store)
                    == nil
            }
            guard waiting.projects.isEmpty else { return waiting }
            settled.append(waiting)
            return nil
        }
        await withTaskGroup(of: Void.self) { tasks in
            for question in [answered] + settled where !question.startsOnHost {
                tasks.addTask { [self] in
                    await runNewGroupSetup(
                        at: question.workspace,
                        only: question.runs.map(Set.init),
                        waiter: .agent(question.agent, runs: question.agentRuns)
                    )
                }
            }
        }
    }

    /// The projects of the workspace `group` with their stores, the root's own left out: its setup is its
    /// window's.
    private func groupSetupProjects(of group: WorkspaceGroup) -> [(project: RootProject, store: ProjectStore)] {
        repository.projects.compactMap { project in
            guard !project.isRoot, group.member(of: project.path) != nil, let store = projectStore(at: project.path)
            else { return nil }
            return (project, store)
        }
    }

    /// What "Run this setup?" shows for `project`, `nil` when its setup runs without asking, it has none or
    /// the user skipped its commands.
    private func question(for project: RootProject, of store: ProjectStore) -> GroupSetupQuestionProject? {
        guard store.setupNeedsApproval() else { return nil }
        let settings = store.workspaceSettings()
        guard let commands = settings.approvable else { return nil }
        return GroupSetupQuestionProject(
            name: project.name,
            root: project.path,
            commands: commands,
            origin: settings.origin,
            changedFiles: store.changedFiles(of: commands)
        )
    }

    /// Runs the setup of each project of the workspace at `folder` that may run without asking, only of
    /// `names` when given, then shows it to `waiter`: starts its agent unless it runs already.
    ///
    /// A failed setup holds the agent: the Setup failed strip names the projects
    /// (``runGroupSetup(at:projects:waiter:)``). Setups that could not start fail the same way.
    private func runNewGroupSetup(at folder: URL, only names: Set<String>? = nil, waiter: GroupSetupWaiter) async {
        let key = PathKey.normalized(folder)
        guard let model = workspace(at: folder), let group = workspaceGroup(of: model) else {
            groupSetups[key] = nil
            return
        }
        // While the projects' stores read the new worktrees the row reads as setting up, so its creator does
        // not take it, without an agent yet, for one whose agent stopped.
        runningSetups[key] = ""
        let targets = await groupSetupTargets(of: group, only: names)
        if workspaces.contains(where: { $0 === model }) { runningSetups[key] = nil }
        // Re-check after await: the workspace may have gone meanwhile.
        guard workspaces.contains(where: { $0 === model }), !removingWorktrees.contains(key) else { return }
        if !targets.isEmpty {
            if let started = runGroupSetup(at: folder, projects: targets, waiter: waiter) {
                _ = await started.value
            } else if groupSetups[key]?.phase != .running {
                // Not a pass: a project's store did not list its worktree, or it was busy, so none of them ran.
                failGroupSetupStart(of: targets, at: folder, waiter: waiter)
            }
            return
        }
        // Projects that failed before and were not asked about still hold the agent on the strip.
        guard groupSetups[key]?.phase != .failed else { return }
        groupSetups[key] = nil
        guard case .agent(let agent, let runs) = waiter else { return }
        // The folder runs no setup of its own: the root's is its window's, the projects' run in their folders.
        finishSetup(nil, run: nil, in: folder, agent: agent, agentRuns: runs)
    }

    /// True when a new workspace of several repositories with the projects of `request` would ask "Run this
    /// setup?" for one of them.
    func groupSetupNeedsApproval(_ request: NewWorkspaceRequest) -> Bool {
        let chosen = Set(request.projects.map { PathKey.normalized($0.projectRoot) })
        return repository.projects.contains { project in
            !project.isRoot && chosen.contains(PathKey.normalized(project.path))
                && projectStore(at: project.path)?.setupNeedsApproval() == true
        }
    }

    /// The second line of the row of a workspace of several repositories while its projects' setups run:
    /// `setting up · api`; `nil` otherwise.
    func groupSetupNote(at path: URL) -> String? {
        guard groupSetups[PathKey.normalized(path)]?.phase == .running else { return nil }
        return runningGroupProject(at: path).map { "setting up · \($0.name)" } ?? "setting up"
    }

    /// The project of the workspace of several repositories at `path` whose setup runs, or comes next, with
    /// its setup's first line; `nil` when none does.
    func runningGroupProject(at path: URL) -> (name: String, command: String)? {
        let key = PathKey.normalized(path)
        guard let state = groupSetups[key], state.phase == .running else { return nil }
        let group = workspaceGroups.first { PathKey.normalized($0.folder) == key }
        for name in state.projects {
            guard let project = repository.projects.first(where: { $0.name == name }),
                let worktree = group?.member(of: project.path)?.worktree,
                let command = projectStore(at: project.path)?.runningSetup(at: worktree)
            else { continue }
            return (name, command)
        }
        return nil
    }
}
