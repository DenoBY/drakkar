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
            snapshot.isSkipped = skippedCommandHashes.contains(hash)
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
        skippedCommandHashes.remove(hash)
        updatePreferences { entry in
            if !entry.approvedCommandHashes.contains(hash) { entry.approvedCommandHashes.append(hash) }
        }
        guard let pending = setupApproval, pending.hash == hash else { return }
        setupApproval = nil
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let outcome = await services.worktrees.setup(pending.workspace, in: project.root, preferences: preferences)
        if let outcome, let workspace = workspaces.first(where: { $0.path == pending.workspace }) {
            reportProblems(
                of: CreatedWorkspace(
                    workspace: Workspace(
                        name: workspace.name,
                        path: workspace.path,
                        branch: workspace.branch,
                        isMain: false
                    ),
                    setup: outcome
                )
            )
        }
        startAgent(in: pending.workspace, agent: pending.agent)
    }

    /// Answers "Run this setup?" with Skip: the agent starts without the setup, and the teardown from
    /// the same file does not run either until the commands are approved.
    package func skipSetup() {
        guard let pending = setupApproval else { return }
        setupApproval = nil
        skippedCommandHashes.insert(pending.hash)
        startAgent(in: pending.workspace, agent: pending.agent)
    }

    // MARK: - Branch name

    /// What is wrong with the branch a New workspace form would make, `nil` when it can be used.
    ///
    /// A blank name is fine: the branch is then `ws-N`. Taken means a local branch of that name exists.
    package func branchNameProblem(type: String?, name: String?) async -> BranchNameProblem? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var taken = Set(copies.compactMap(\.branch))
        do {
            taken.formUnion(try await services.git.refs(in: project.root).filter { $0.kind == .local }.map(\.name))
        } catch {
            // The manager refuses an existing branch itself; the form just cannot say so early.
            Self.log.error("Branch list failed: \(String(describing: error), privacy: .private)")
        }
        return BranchNameProblem.check(BranchName.compose(type: type, name: name), existing: taken)
    }
}
