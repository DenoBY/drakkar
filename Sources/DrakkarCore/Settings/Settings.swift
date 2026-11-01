import Foundation

/// User settings from the Settings window, stored as JSON.
package struct Settings: Sendable, Hashable, Codable {
    package enum StartBehavior: String, Sendable, Codable { case reopen, welcome }
    package enum CursorStyle: String, Sendable, Codable { case block, bar, underline }
    package enum OptionKey: String, Sendable, Codable { case symbols, leftMeta, bothMeta }
    package enum ReviewOpenMode: String, Sendable, Codable { case diff, final }

    // General
    package var onStart: StartBehavior = .reopen
    package var askBeforeQuitWhileWorking = true
    /// ⌘W on a shell pane, × on a tab, Close tab and Close other tabs ask first while a program runs
    /// in front of a shell (Close pane).
    package var askBeforeClosingRunningPane = true
    /// Closing a tab whose agent works or waits asks first, as does ⌘W on such an agent in a split
    /// (Close tab).
    package var askBeforeClosingWorkingAgent = true
    /// True in files where Close pane and Close tab are separate switches; a file without it comes
    /// from a version with one switch for both (see ``init(from:)``).
    package var closingSwitchesSplit = true
    package var checkForUpdates = true
    /// Pauses idle system sleep while an agent is working; the display can still turn off.
    package var keepAwakeWhileWorking = true

    // Appearance
    package var interfaceFontSize: Double = 13
    package var terminalFont = DesignTokens.Font.mono
    package var terminalFontSize: Double = 12

    // Terminal
    /// Shell path, `nil` for the login shell.
    package var shell: String?
    package var scrollbackLines = 10_000
    package var cursor: CursorStyle = .bar
    package var optionKey: OptionKey = .symbols
    package var copyOnSelect = false

    // Agents
    /// Path to each agent's program; an agent left out is looked up in the login shell.
    package var agentPaths: [AgentKind: String] = [:]
    /// Where each category of notifications shows and its sound.
    package var notifications = NotificationSettings()
    package var dockBadge = true
    /// What each agent shows under its prompt; an agent left out has no choice yet, see
    /// ``statusLineMode(of:userHasOwn:)``.
    package var statusLines: [AgentKind: StatusLineMode] = [:]
    /// The parts of Drakkar's own status line.
    package var statusLineSegments = StatusLineSegments()
    /// Slug of the flow projects use unless they pick another one.
    package var defaultFlow = Flow.firstSlug

    // Workspaces & Git
    /// Where new workspaces go: a path from `~` or `/` (see `WorktreeLocation`), or a folder of the
    /// repository for the in-repository layout of older versions.
    package var worktreesFolder = WorktreeLocation.defaultRoot
    /// Prefix of the workspace branches older versions made, such as `worktree-ws-3`.
    ///
    /// New workspaces get `type/name` or `ws-N`; the prefix is only recognized.
    package var branchPrefix = Settings.legacyBranchPrefix
    /// The types offered before a branch name in New workspace, such as `feature` in `feature/login`.
    package var branchTypes = BranchName.defaultTypes
    /// Whether Delete removes a merged workspace branch unless the user picks otherwise.
    package var deleteBranchWhenMerged = true
    /// Whether agents may create workspaces through Drakkar's tools, such as child workspaces for a task.
    package var agentsCanCreateWorkspaces = true
    package var fetchIntervalMinutes = 10
    package var reviewOpenMode: ReviewOpenMode = .diff
    /// Edits in the Files editor go to disk by themselves after a pause in typing.
    package var autosave = true
    package var shortcutsFollowKeyPosition = true

    // Keymap
    /// Command identifier → shortcut, only the ones the user changed; an empty shortcut means none.
    package var keymap: [String: String] = [:]

    package init() {}
}

extension Settings {
    /// The workspaces folder of older versions, inside the repository.
    package static let oldDefaultWorktreesFolder = ".worktrees"
    /// The branch prefix of older versions.
    package static let legacyBranchPrefix = "worktree-"

    /// Returns the root new workspaces go to, `nil` when the setting names a folder inside the repository.
    package func worktreesRoot(home: URL) -> URL? {
        WorktreeLocation.root(setting: worktreesFolder, home: home)
    }

    /// The folder inside the repository that holds in-repository workspaces.
    ///
    /// The setting itself when it is relative, else the old default, where workspaces made by older
    /// versions still live.
    package var inRepositoryWorktreesFolder: String {
        let folder = worktreesFolder.trimmingCharacters(in: .whitespaces)
        guard !folder.hasPrefix("/"), folder != "~", !folder.hasPrefix("~/") else {
            return Self.oldDefaultWorktreesFolder
        }
        let trimmed = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? Self.oldDefaultWorktreesFolder : trimmed
    }

    /// Whether an agent that needs the user notifies at all; setting it turns the window and macOS on or off.
    package var notifyWhenNeedsYou: Bool {
        get { notifications.isShown(.needsYou) }
        set { notifications.setShown(newValue, for: .needsYou) }
    }

    /// Whether an agent that finished or failed notifies at all; setting it turns the window and macOS on or off.
    package var notifyWhenFinished: Bool {
        get { notifications.isShown(.finished) }
        set { notifications.setShown(newValue, for: .finished) }
    }

    /// What Delete does with a workspace branch unless the user picks otherwise.
    package var defaultBranchChoice: BranchChoice {
        deleteBranchWhenMerged ? .ifMerged : .keep
    }
}
