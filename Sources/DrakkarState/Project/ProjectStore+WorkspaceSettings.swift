import DrakkarCore
import DrakkarServices
import Foundation

/// Where a project's setup and teardown come from.
package enum WorkspaceSettingsSource: Sendable, Hashable {
    /// `.drakkar/workspace.json`: read-only in Drakkar, its commands run only once approved.
    case repoFile
    /// Typed in Drakkar and kept in its preferences: editable, runs without asking.
    case drakkar
}

/// The workspace settings of a project, as Workspace settings and Settings show them.
package struct WorkspaceSettingsSnapshot: Sendable, Hashable {
    package var source: WorkspaceSettingsSource
    package var setup: String?
    package var teardown: String?
    /// Patterns in gitignore syntax of the untracked files copied into a new workspace.
    package var copy: [String]
    /// True when `copy` comes from the repository (`.drakkar/workspace.json` or `.worktreeinclude`).
    package var copyFromRepository: Bool
    /// The repository's commands as written in its file; `nil` for Drakkar's own.
    package var repositoryCommands: WorkspaceCommands?
    /// True when the commands may run without asking: the user's own, or approved exactly as they are now.
    package var isApproved: Bool
    /// True when the user answered "Run this setup?" with Skip: the commands are not run and not asked again.
    package var isSkipped: Bool
    /// The setup and teardown someone other than the user saved, while they wait for Allow; `setup`
    /// and `teardown` show them.
    package var pending: WorkspaceCommandsAwaitingAllow?
    /// The commands with the fingerprints of `.drakkar/` that run only once approved: the
    /// repository's, those waiting for Allow and those the user allowed; `nil` for the user's own.
    package var approvable: WorkspaceCommands?
    /// Who wrote ``approvable``, for "Run this setup?".
    package var origin: SetupOrigin = .repository

    /// An id of the repository's commands for display; `nil` for Drakkar's own.
    package var commandHash: String? { repositoryCommands?.hash }
}

/// A setup and teardown saved by someone other than the user, waiting for the user's Allow.
package struct WorkspaceCommandsAwaitingAllow: Sendable, Hashable {
    package var by: PendingWorkspaceCommands.Author
    /// The commands with the fingerprints of `.drakkar/`: Allow approves them only while they are
    /// still exactly these.
    package var commands: WorkspaceCommands
}

/// A workspace waiting for the answer to "Run this setup?"; its agent starts after it.
package struct SetupWaiter: Sendable, Hashable {
    package var workspace: URL
    package var agent: AgentKind
    /// False for Run setup now in a workspace whose agent already runs: the answer starts no agent.
    package var startsAgent = true
}

/// A setup the user did not type waiting for "Run this setup?", with every workspace that waits for the answer.
///
/// One question stands for one exact set of commands: workspaces made while it is open with the
/// same commands join it, and its answer covers them all.
package struct SetupApproval: Sendable, Hashable {
    /// The first workspace that asked; the dialog names it.
    package var workspace: URL
    package var command: String
    /// The setup and teardown the question shows; Run approves exactly this text.
    package var commands: WorkspaceCommands
    package var agent: AgentKind
    /// False for Run setup now in a workspace whose agent already runs: the answer starts no agent.
    package var startsAgent = true
    /// Who wrote the commands: the repository's file, an agent, or the file they were moved from.
    package var origin: SetupOrigin = .repository
    /// Files under `.drakkar/` that differ from what the user approved last, for "Changed since you approved".
    package var changedFiles: [String] = []
    /// Workspaces that asked the same question after the first, in order.
    package var alsoWaiting: [SetupWaiter] = []

    /// The id the dialog answers with.
    package var hash: String { commands.hash }

    /// Every workspace the answer covers, the first one first.
    package var waiting: [SetupWaiter] {
        [SetupWaiter(workspace: workspace, agent: agent, startsAgent: startsAgent)] + alsoWaiting
    }

    /// How many workspaces the answer covers.
    package var workspaceCount: Int { 1 + alsoWaiting.count }

    /// The question without the workspace whose normalized path is `key`: the next one waiting takes
    /// the first place; `nil` when no workspace is left to answer for.
    func without(_ key: String) -> SetupApproval? {
        var approval = self
        approval.alsoWaiting.removeAll { PathKey.normalized($0.workspace) == key }
        guard PathKey.normalized(workspace) == key else { return approval }
        guard !approval.alsoWaiting.isEmpty else { return nil }
        let next = approval.alsoWaiting.removeFirst()
        approval.workspace = next.workspace
        approval.agent = next.agent
        approval.startsAgent = next.startsAgent
        return approval
    }
}

extension ProjectStore {
    /// Reads the project's setup, teardown and copy list from the repository's file, else from Drakkar.
    package func workspaceSettings() -> WorkspaceSettingsSnapshot {
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let settings = ProjectWorkspaceSettings.read(project: project.root, preferences: preferences)
        let approvable = settings.commandSource.approvable
        var snapshot = WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: settings.setup,
            teardown: settings.teardown,
            copy: settings.copy,
            copyFromRepository: settings.copyFromRepository,
            repositoryCommands: nil,
            isApproved: approvable.map(preferences.approvedCommands.contains) ?? true,
            isSkipped: approvable.map(preferences.skippedCommands.contains) ?? false,
            approvable: approvable,
            origin: settings.commandSource.origin
        )
        switch settings.commandSource {
        case .repository(let commands):
            snapshot.source = .repoFile
            snapshot.repositoryCommands = commands
            // Written to the file by Save as… or an agent while they waited: the author stays named
            // until they are allowed, as long as the file still holds their text.
            if let waiting = preferences.pendingCommands, !snapshot.isApproved,
                Self.sameText(waiting.setup, commands.setup), Self.sameText(waiting.teardown, commands.teardown)
            {
                snapshot.pending = WorkspaceCommandsAwaitingAllow(by: waiting.by, commands: commands)
            }
        case .awaitingAllow(let commands, let author):
            snapshot.pending = WorkspaceCommandsAwaitingAllow(by: author, commands: commands)
        case .checked, .preferences:
            break
        }
        return snapshot
    }

    /// The files of `.drakkar/` that changed since the user last approved commands of this project.
    func changedFiles(of commands: WorkspaceCommands) -> [String] {
        let approved = app?.preferences(for: project.root).approvedCommands ?? []
        return commands.changedFiles(since: approved)
    }

    /// Done in Workspace settings: keeps the commands and the copy list in Drakkar.
    ///
    /// A setup or teardown that differs from what the card showed is the user's own text: it replaces
    /// what waited for Allow and runs without asking. Commands left as shown stay what they are now,
    /// so a Done that only edits the copy list leaves commands waiting for Allow waiting, those an
    /// agent put in place of the shown ones since included.
    ///
    /// - Parameters:
    ///   - setup: Run in each new workspace; blank clears it.
    ///   - teardown: Run before a workspace is removed; blank clears it.
    ///   - copy: Patterns of the untracked files copied; the default list is kept as "not changed".
    ///   - shown: The settings the card read and showed the fields from.
    /// - Returns: False, nothing saved, when the repository's file supplies the commands: the card
    ///   holding the edits says so (``WorkspaceSettingsDraft/isOverridden``).
    @discardableResult
    package func saveWorkspaceSettings(
        setup: String?,
        teardown: String?,
        copy: [String],
        shown: WorkspaceSettingsSnapshot
    ) -> Bool {
        guard workspaceSettings().source == .drakkar else { return false }
        let setup = WorkspaceConfig.normalizedCommand(setup)
        let teardown = WorkspaceConfig.normalizedCommand(teardown)
        // Against what the card showed, not what is kept now: commands swapped since are not the user's.
        let isTyped = !Self.sameText(setup, shown.setup) || !Self.sameText(teardown, shown.teardown)
        updatePreferences { entry in
            entry.workspaceSetupAnswered = true
            if isTyped {
                entry.setupCommand = setup
                entry.teardownCommand = teardown
                entry.pendingCommands = nil
                entry.commandsCheckScripts = false
            }
            entry.copyPaths = copy == WorkspaceConfig.defaultCopy ? nil : copy
        }
        if isTyped { setupCommand = setup }
        workspaceConfigRevision += 1
        // A setup typed here is the project's setup as much as one from the file: strips offer it.
        promoteSharedDatabaseStrips()
        return true
    }

    /// Done in Workspace settings with nothing edited: the question about setting up workspaces is answered.
    package func markWorkspaceSetupAnswered() {
        guard app?.preferences(for: project.root).workspaceSetupAnswered == false else { return }
        updatePreferences { $0.workspaceSetupAnswered = true }
    }

    /// Allow in Workspace settings: approves the commands waiting for it, exactly as the card showed them.
    ///
    /// Commands kept in Drakkar become the project's setup and teardown, still checked against the
    /// scripts of `.drakkar/` they were allowed with; those in `.drakkar/workspace.json` stay there. A
    /// "Run this setup?" for the same commands is answered with Run.
    ///
    /// - Parameter shown: ``WorkspaceSettingsSnapshot/pending`` as the card showed it.
    /// - Returns: False, nothing allowed, when the commands or the scripts changed since they were shown.
    @discardableResult
    package func allowWorkspaceCommands(shown: WorkspaceCommands) async -> Bool {
        let settings = workspaceSettings()
        guard let pending = settings.pending, Self.normalized(pending.commands) == Self.normalized(shown) else {
            return false
        }
        let commands = pending.commands
        let keptInDrakkar = settings.source == .drakkar
        updatePreferences { entry in
            if keptInDrakkar {
                entry.setupCommand = commands.setup
                entry.teardownCommand = commands.teardown
                entry.commandsCheckScripts = true
            }
            entry.pendingCommands = nil
            entry.skippedCommands.removeAll { $0 == commands }
            if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
        }
        if keptInDrakkar { setupCommand = commands.setup }
        workspaceConfigRevision += 1
        if let question = setupApprovals.first(where: { $0.commands == commands }) {
            await approveSetup(hash: question.hash)
        }
        return true
    }

    /// True when two commands are one once normalized: `"npm ci\n"` is `"npm ci"`.
    private static func sameText(_ one: String?, _ other: String?) -> Bool {
        WorkspaceConfig.normalizedCommand(one) == WorkspaceConfig.normalizedCommand(other)
    }

    private static func normalized(_ commands: WorkspaceCommands) -> WorkspaceCommands {
        WorkspaceCommands(
            setup: WorkspaceConfig.normalizedCommand(commands.setup),
            teardown: WorkspaceConfig.normalizedCommand(commands.teardown),
            files: commands.files
        )
    }

    /// Answers "Run this setup?" with Run: approves the exact commands that question showed.
    ///
    /// The setup runs now in every workspace waiting on the question, side by side, and each one's
    /// agent starts once its setup passed. The teardown of the same file may run from now on. An
    /// answer to a question no longer pending approves nothing.
    ///
    /// - Parameter hash: ``SetupApproval/hash`` of the question answered.
    package func approveSetup(hash: String) async {
        guard let index = setupApprovals.firstIndex(where: { $0.hash == hash }) else { return }
        let pending = setupApprovals.remove(at: index)
        let commands = pending.commands
        updatePreferences { entry in
            entry.skippedCommands.removeAll { $0 == commands }
            if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
        }
        await withTaskGroup(of: Void.self) { group in
            for waiter in pending.waiting {
                group.addTask { [self] in
                    await runSetup(in: waiter.workspace, agent: waiter.agent, agentRuns: !waiter.startsAgent)
                }
            }
        }
    }

    /// Answers the first "Run this setup?" with Skip: every workspace waiting on it starts its agent
    /// without the setup, and the teardown from the same file does not run either until the commands
    /// are approved.
    package func skipSetup() {
        guard !setupApprovals.isEmpty else { return }
        let pending = setupApprovals.removeFirst()
        updatePreferences { entry in
            if !entry.skippedCommands.contains(pending.commands) { entry.skippedCommands.append(pending.commands) }
        }
        for waiter in pending.waiting {
            setSetupStatus(.skipped(SkippedSetup(command: pending.command)), at: waiter.workspace)
            if waiter.startsAgent { startAgent(in: waiter.workspace, agent: waiter.agent) }
        }
    }

    // MARK: - Branch name

    /// What is wrong with the branch a New workspace form would make, `nil` when it can be used.
    ///
    /// A blank name is fine: the branch is then `ws-N`. Taken means a local branch of that name exists,
    /// here or, for a linked workspace, in any project of `alsoIn`.
    ///
    /// - Parameters:
    ///   - type: The branch type chosen in the form, `nil` for none.
    ///   - name: What the user typed.
    ///   - alsoIn: Roots of the other projects of a linked workspace.
    /// - Returns: The problem; `.takenIn` names the other repository that has the branch.
    package func branchNameProblem(type: String?, name: String?, alsoIn: [URL] = []) async -> BranchNameProblem? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let branch = BranchName.compose(type: type, name: name)
        if let problem = BranchNameProblem.check(branch, existing: await takenBranches(in: project.root)) {
            return problem
        }
        for root in alsoIn where await takenBranches(in: root).contains(branch) {
            return .takenIn(branch: branch, repository: root.standardizedFileURL.lastPathComponent)
        }
        return nil
    }

    /// Local branches of the project at `root` and the branches its known copies have checked out.
    func takenBranches(in root: URL) async -> Set<String> {
        let store = projectStore(at: root)
        var taken = Set(store?.copies.compactMap(\.branch) ?? [])
        do {
            taken.formUnion(try await services.git.refs(in: root).filter { $0.kind == .local }.map(\.name))
        } catch {
            // The manager refuses an existing branch itself; the form just cannot say so early.
            Self.log.error("Branch list failed: \(String(describing: error), privacy: .private)")
        }
        return taken
    }
}
