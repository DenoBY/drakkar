import DrakkarModel
import Foundation

/// User settings from the Settings window, stored as JSON.
package struct Settings: Sendable, Hashable, Codable {
    package enum StartBehavior: String, Sendable, Codable { case reopen, welcome }
    package enum CursorStyle: String, Sendable, Codable { case block, bar, underline }
    package enum OptionKey: String, Sendable, Codable { case symbols, leftMeta, bothMeta }
    package enum ReviewOpenMode: String, Sendable, Codable { case diff, final }

    package var onStart: StartBehavior = .reopen
    package var askBeforeQuitWhileWorking = true
    /// ⌘W on a shell pane, × on a tab, Close tab and Close other tabs ask first while a program runs
    /// in front of a shell (Close pane).
    package var askBeforeClosingRunningPane = true
    /// Closing a tab whose agent works or waits asks first, as does ⌘W on such an agent in a split
    /// (Close tab).
    package var askBeforeClosingWorkingAgent = true
    package var checkForUpdates = true
    /// Pauses idle system sleep while an agent is working; the display can still turn off.
    package var keepAwakeWhileWorking = true
    /// Whether ``keepAwakeWhileWorking`` holds on battery too.
    package var keepAwakeOnBattery = true

    package var interfaceFontSize: Double = 13
    package var terminalFont = DesignTokens.Font.mono
    package var terminalFontSize: Double = 12

    /// Shell path, `nil` for the login shell.
    package var shell: String?
    package var scrollbackLines = 10_000
    package var cursor: CursorStyle = .bar
    package var optionKey: OptionKey = .symbols
    package var copyOnSelect = false

    /// The agent the user picked as the main one; `nil` until then.
    package var chosenMainAgent: AgentKind?
    /// Path to each agent's program; an agent left out is looked up in the login shell.
    package var agentPaths: [AgentKind: String] = [:]
    package var askModels: [AgentKind: String] = [:]
    /// Where each category of notifications shows and its sound.
    package var notifications = NotificationSettings()
    package var dockBadge = true
    /// The parts of the focused agent's usage in the window's status bar.
    package var statusBarParts = StatusBarParts()
    /// Slug of the flow projects use unless they pick another one.
    package var defaultFlow = Flow.firstSlug
    /// The folder and the permission mode of the Scratch agent.
    package var scratch = ScratchSettings()

    /// This Mac's proxy for its agents; `nil` until the first start took the one of the agent's settings file, once.
    package var agentProxy: MacProxySetting?

    /// Where new workspaces go: a path from `~` or `/` (see `WorktreeLocation`), or a folder of the
    /// repository for the in-repository layout of older versions.
    package var worktreesFolder = WorktreeLocation.defaultRoot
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
    /// Rename in the Files tree asks the language servers what else must change.
    package var updateReferencesOnRename = true
    package var shortcutsFollowKeyPosition = true
    /// The folders the Files tree, Open file and Find in files leave out of every project, as the user changed them.
    package var excludedFolders = ExcludedFolderSettings()

    /// Command identifier → shortcut, only the ones the user changed; an empty shortcut means none.
    package var keymap: [String: String] = [:]

    package init() {}
}

extension Settings {
    package var keepAwake: KeepAwake { KeepAwake(enabled: keepAwakeWhileWorking, onBattery: keepAwakeOnBattery) }

    /// The agent that starts where neither the user, nor a tab, a conversation or an automation names one.
    package var mainAgent: AgentKind { chosenMainAgent ?? .defaultAgent }

    /// The main agent, or the first one that works with `ability` when the main one does not.
    package func mainAgent(for ability: AgentAbility) -> AgentKind {
        mainAgent.isAble(to: ability) ? mainAgent : AgentKind.offered(for: ability).first ?? .defaultAgent
    }

    /// The agent that starts in tabs and workspaces of a server with `agents`, the main one when it is there; `nil`
    /// means this Mac.
    package func mainAgent(among agents: [AgentKind]?) -> AgentKind {
        guard let agents, !agents.contains(mainAgent) else { return mainAgent }
        return agents.first ?? .defaultAgent
    }

    /// The in-repository workspaces folder when the Location setting names none.
    package static let inRepositoryDefaultWorktreesFolder = WorktreeLocation.inRepositoryDefaultFolder

    /// Returns the root new workspaces go to, `nil` when the setting names a folder inside the repository.
    package func worktreesRoot(home: URL) -> URL? {
        WorktreeLocation.root(setting: worktreesFolder, home: home)
    }

    /// The folder inside the repository that holds in-repository workspaces.
    ///
    /// The setting itself when it is relative, else the default in-repository folder, where workspaces made by older
    /// versions still live.
    package var inRepositoryWorktreesFolder: String {
        WorktreeLocation.inRepositoryFolder(setting: worktreesFolder)
    }

    /// What Delete does with a workspace branch unless the user picks otherwise.
    package var defaultBranchChoice: BranchChoice {
        deleteBranchWhenMerged ? .ifMerged : .keep
    }
}
