import DrakkarCore
import Foundation
import os

/// The workspace settings a project uses: from the repository's files, else from Drakkar's preferences.
package struct ProjectWorkspaceSettings: Sendable, Hashable {
    /// Where the setup and teardown commands come from.
    package enum CommandSource: Sendable, Hashable {
        /// `.drakkar/workspace.json`: the commands run only once the user approves exactly this text.
        case repository(WorkspaceCommands)
        /// Typed by the user in Drakkar: they run without asking.
        case preferences
    }

    package var setup: String?
    package var teardown: String?
    /// Patterns in gitignore syntax of the untracked files copied into a new workspace.
    package var copy: [String]
    package var commandSource: CommandSource
    /// True when `copy` comes from `.drakkar/workspace.json` or `.worktreeinclude`.
    package var copyFromRepository: Bool

    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    package init(
        setup: String? = nil,
        teardown: String? = nil,
        copy: [String] = WorkspaceConfig.defaultCopy,
        commandSource: CommandSource = .preferences,
        copyFromRepository: Bool = false
    ) {
        self.setup = setup
        self.teardown = teardown
        self.copy = copy
        self.commandSource = commandSource
        self.copyFromRepository = copyFromRepository
    }

    /// Reads the settings of a project.
    ///
    /// With `.drakkar/workspace.json` present its commands are the project's, even when it leaves one
    /// out. The copy list is the file's `copy`, else `.worktreeinclude`, else the preferences' list,
    /// else `WorkspaceConfig.defaultCopy`.
    ///
    /// - Parameters:
    ///   - project: Root of the main checkout.
    ///   - preferences: What the user set in Drakkar for the project.
    /// - Returns: The commands, the copy list and where they come from.
    package static func read(project: URL, preferences: ProjectPreferences) -> ProjectWorkspaceSettings {
        let config = repositoryConfig(project: project)
        let include = FileManager.default
            .contents(atPath: project.appending(path: WorkspaceConfig.worktreeIncludePath).path(percentEncoded: false))
            .map { WorkspaceConfig.worktreeInclude($0.lossyUTF8) }
        let repositoryCopy = config?.copy ?? include
        var settings = ProjectWorkspaceSettings(
            copy: repositoryCopy ?? preferences.copyPaths ?? WorkspaceConfig.defaultCopy,
            copyFromRepository: repositoryCopy != nil
        )
        if let config {
            settings.setup = nonEmpty(config.setup)
            settings.teardown = nonEmpty(config.teardown)
            settings.commandSource = .repository(
                WorkspaceCommands(
                    setup: config.setup,
                    teardown: config.teardown,
                    files: DrakkarFolder.fingerprints(in: project)
                )
            )
        } else {
            settings.setup = nonEmpty(preferences.setupCommand)
            settings.teardown = nonEmpty(preferences.teardownCommand)
        }
        return settings
    }

    /// Returns `needsApproval` when `command` comes from the repository and the user has not approved it.
    ///
    /// - Returns: `nil` when the command may run.
    package func approvalNeeded(for command: String, preferences: ProjectPreferences) -> SetupOutcome? {
        guard case .repository(let commands) = commandSource, !preferences.approvedCommands.contains(commands) else {
            return nil
        }
        return .needsApproval(command: command, commands: commands)
    }

    private static func repositoryConfig(project: URL) -> WorkspaceConfig? {
        let file = project.appending(path: WorkspaceConfig.relativePath)
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        do {
            return try WorkspaceConfig.decode(data)
        } catch {
            // A broken file must not stop New workspace; Drakkar's own settings apply meanwhile.
            log.error("Ignoring \(WorkspaceConfig.relativePath, privacy: .public): \(error, privacy: .private)")
            return nil
        }
    }

    private static func nonEmpty(_ command: String?) -> String? {
        guard let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return command
    }
}
