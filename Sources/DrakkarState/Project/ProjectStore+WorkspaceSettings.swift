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
    /// The hash of the repository's commands; `nil` for Drakkar's own.
    package var commandHash: String?
    /// True when the repository's commands are approved.
    package var isApproved: Bool
    /// True when the user answered "Run this setup?" with Skip: the commands are not run and not asked again.
    package var isSkipped: Bool
}

/// A repository setup waiting for "Run this setup?"; the new workspace's agent waits with it.
package struct SetupApproval: Sendable, Hashable {
    package var workspace: URL
    package var command: String
    package var hash: String
    package var agent: AgentKind
    /// False for Run setup now in a workspace whose agent already runs: the answer starts no agent.
    package var startsAgent = true
}

extension ProjectStore {
    /// Reads the project's setup, teardown and copy list from the repository's file, else from Drakkar.
    package func workspaceSettings() -> WorkspaceSettingsSnapshot {
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let settings = ProjectWorkspaceSettings.read(project: project.root, preferences: preferences)
        var snapshot = WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: settings.setup,
            teardown: settings.teardown,
            copy: settings.copy,
            copyFromRepository: settings.copyFromRepository,
            commandHash: nil,
            isApproved: true,
            isSkipped: false
        )
        if case .repository(let hash) = settings.commandSource {
            snapshot.source = .repoFile
            snapshot.commandHash = hash
            snapshot.isApproved = preferences.approvedCommandHashes.contains(hash)
            snapshot.isSkipped = preferences.skippedCommandHashes.contains(hash)
        }
        return snapshot
    }

    /// Keeps the commands and the copy list typed in Drakkar.
    ///
    /// - Parameters:
    ///   - setup: Run in each new workspace; blank clears it.
    ///   - teardown: Run before a workspace is removed; blank clears it.
    ///   - copy: Patterns of the untracked files copied; the default list is kept as "not changed".
    /// - Returns: False, and nothing is saved, when the repository's file supplies the commands.
    @discardableResult
    package func saveWorkspaceSettings(setup: String?, teardown: String?, copy: [String]) -> Bool {
        guard workspaceSettings().source == .drakkar else { return false }
        let setup = Self.command(setup)
        updatePreferences { entry in
            entry.setupCommand = setup
            entry.teardownCommand = Self.command(teardown)
            entry.copyPaths = copy == WorkspaceConfig.defaultCopy ? nil : copy
        }
        setupCommand = setup
        return true
    }

    private static func command(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Approves the repository's commands with this hash.
    ///
    /// A setup waiting for it runs now and its agent starts. The teardown of the same file may run
    /// from now on.
    package func approveSetup(hash: String) async {
        updatePreferences { entry in
            entry.skippedCommandHashes.removeAll { $0 == hash }
            if !entry.approvedCommandHashes.contains(hash) { entry.approvedCommandHashes.append(hash) }
        }
        guard let pending = setupApproval, pending.hash == hash else { return }
        setupApproval = nil
        await runSetup(in: pending.workspace, agent: pending.agent, agentRuns: !pending.startsAgent)
    }

    /// Answers "Run this setup?" with Skip: the agent starts without the setup, and the teardown from
    /// the same file does not run either until the commands are approved.
    package func skipSetup() {
        guard let pending = setupApproval else { return }
        setupApproval = nil
        updatePreferences { entry in
            if !entry.skippedCommandHashes.contains(pending.hash) { entry.skippedCommandHashes.append(pending.hash) }
        }
        setSetupStatus(.skipped(SkippedSetup(command: pending.command)), at: pending.workspace)
        if pending.startsAgent { startAgent(in: pending.workspace, agent: pending.agent) }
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
