import DrakkarCore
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
    /// Files under `.drakkar/` that differ from what the user approved last, for "Changed since you approved".
    package var changedFiles: [String]
}

/// "Run this setup?" for a new workspace of several repositories: one question for the commands of every
/// chosen project that the user did not type and neither approved nor skipped as they are now.
///
/// The folder's store keeps it; its agent starts once the question is answered and the setups ran.
package struct GroupSetupApproval: Sendable, Hashable {
    /// The workspace's folder.
    package var workspace: URL
    /// The agent the workspace was made for.
    package var agent: AgentKind
    /// The projects asked about, in the folder's order.
    package var projects: [GroupSetupQuestionProject]
    /// What went wrong while the workspace was made, for the notice once its setups ended.
    var problems: [String] = []
}

extension ProjectStore {
    /// The "Run this setup?" of a new workspace of several repositories the window shows: the first in line.
    package var groupSetupApproval: GroupSetupApproval? { groupSetupApprovals.first }

    /// Runs the setups of the projects of a new workspace of several repositories, or asks "Run this setup?"
    /// for those whose commands the user did not type and neither approved nor skipped, then starts its
    /// agent.
    ///
    /// The projects run one after another in the folder's order through ``runGroupSetup(at:projects:)``;
    /// while the question waits, the workspace's ``groupSetup(at:)`` waits for approval. A project whose
    /// commands the user skipped runs nothing. A trial asks nothing: it runs only what the user allowed.
    ///
    /// - Parameters:
    ///   - model: The workspace's row.
    ///   - group: Its record.
    ///   - request: What the workspace was made for: its agent and whether it is a trial.
    ///   - problems: What went wrong while it was made, for the notice once its setups ended.
    func setUpNewGroup(
        _ model: WorkspaceModel,
        group: WorkspaceGroup,
        request: NewWorkspaceRequest,
        problems: [String]
    ) async {
        let projects = groupSetupProjects(of: group)
        let asked = request.setupTrial ? [] : projects.compactMap { question(for: $0.project, of: $0.store) }
        guard asked.isEmpty else {
            groupSetupApprovals.append(
                GroupSetupApproval(workspace: model.path, agent: request.agent, projects: asked, problems: problems)
            )
            groupSetups[PathKey.normalized(model.path)] = GroupSetupState(
                phase: .waitingForApproval,
                projects: projects.filter { $0.store.workspaceSettings().setup != nil }.map(\.project.name),
                failures: []
            )
            return
        }
        await runNewGroupSetup(
            at: model.path,
            agent: request.agent,
            startsAgent: !request.setupTrial,
            problems: problems
        )
    }

    /// Answers the first "Run this setup?" of a workspace of several repositories with Run: approves the
    /// exact commands it showed in each project's own settings, then runs the setups of the workspace's
    /// projects and starts its agent.
    ///
    /// Another question still waiting for the same commands no longer asks about them. An answer to a
    /// question no longer pending approves nothing.
    ///
    /// - Parameter folder: The workspace's folder, as ``GroupSetupApproval/workspace`` names it.
    package func approveGroupSetup(at folder: URL) async {
        guard let question = takeGroupQuestion(at: folder) else { return }
        for project in question.projects {
            let commands = project.commands
            projectStore(at: project.root)?.updatePreferences { entry in
                entry.skippedCommands.removeAll { $0 == commands }
                if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
            }
        }
        await settleAnswered(question)
    }

    /// Answers the first "Run this setup?" of a workspace of several repositories with Skip: the projects
    /// it named run nothing, now and in new workspaces, until their commands change; the others' setups
    /// run and the agent starts.
    ///
    /// - Parameter folder: The workspace's folder, as ``GroupSetupApproval/workspace`` names it.
    package func skipGroupSetup(at folder: URL) async {
        guard let question = takeGroupQuestion(at: folder) else { return }
        for project in question.projects {
            let commands = project.commands
            projectStore(at: project.root)?.updatePreferences { entry in
                if !entry.skippedCommands.contains(commands) { entry.skippedCommands.append(commands) }
            }
        }
        await settleAnswered(question)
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
            for question in [answered] + settled {
                tasks.addTask { [self] in
                    await runNewGroupSetup(
                        at: question.workspace,
                        agent: question.agent,
                        startsAgent: true,
                        problems: question.problems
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

    /// Runs the setup of each project of the workspace at `folder` that may run without asking, then starts
    /// its agent and shows what went wrong.
    ///
    /// A failed setup does not hold the agent: the notice names it.
    private func runNewGroupSetup(at folder: URL, agent: AgentKind, startsAgent: Bool, problems: [String]) async {
        let key = PathKey.normalized(folder)
        guard let model = workspace(at: folder), let group = workspaceGroup(of: model) else {
            groupSetups[key] = nil
            return
        }
        var targets: [GroupSetupTarget] = []
        for (project, store) in groupSetupProjects(of: group) {
            let settings = store.workspaceSettings()
            guard settings.setup != nil, settings.runsWithoutAsking, let member = group.member(of: project.path)
            else { continue }
            // Its store learns of the new worktree from git: a setup runs only in a listed workspace.
            if store.workspace(at: member.worktree) == nil { await store.refreshGit() }
            targets.append(GroupSetupTarget(name: project.name, store: store, worktree: member.worktree))
        }
        // Re-check after await: the workspace may have gone meanwhile.
        guard workspaces.contains(where: { $0 === model }), !removingWorktrees.contains(key) else { return }
        var runs: [GroupSetupRun] = []
        if targets.isEmpty {
            groupSetups[key] = nil
        } else if let started = runGroupSetup(at: folder, projects: targets) {
            runs = await started.value
            // Re-check after await: the workspace may have been deleted while its setups ran.
            guard workspaces.contains(where: { $0 === model }) else { return }
        }
        let failed = runs.compactMap { entry in
            entry.run.flatMap(Self.setupProblem(of:)).map { "\(entry.project): \($0)" }
        }
        if !failed.isEmpty {
            notice = .failure(
                title: "\(model.name) created with problems",
                detail: (problems + failed).joined(separator: " · ")
            )
        }
        guard startsAgent else { return }
        // The folder runs no setup of its own: the root's is its window's, the projects' ran in their folders.
        finishSetup(nil, run: nil, in: folder, agent: agent, agentRuns: false)
    }

    /// What went wrong with a project's setup run after its workspace was made, `nil` when it passed.
    static func setupProblem(of run: WorkspaceCommandRun) -> String? {
        switch run.result {
        case .succeeded: nil
        case .failed(let status): "its setup exited with code \(status)"
        case .couldNotStart(let reason): "its setup did not start: \(reason)"
        case .cancelled: "its setup was stopped"
        case .keptChanges(let path): "its setup did not run: \(path) was changed there"
        case .notApproved: "its setup waits for Allow, so it did not run"
        }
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
        let key = PathKey.normalized(path)
        guard let state = groupSetups[key], state.phase == .running else { return nil }
        let group = workspaceGroups.first { PathKey.normalized($0.folder) == key }
        for name in state.projects {
            guard let project = repository.projects.first(where: { $0.name == name }),
                let worktree = group?.member(of: project.path)?.worktree,
                projectStore(at: project.path)?.runningSetup(at: worktree) != nil
            else { continue }
            return "setting up · \(name)"
        }
        return "setting up"
    }
}
