import DrakkarServices
import DrakkarState
import Foundation

/// Where one launch of the app keeps its data and which outside world it talks to.
///
/// The user's launch (``user(folder:)``) works on the user's own folders, claude and Notification
/// Center. An end-to-end scenario launches the same app with ``scenario(root:fakeClaude:)``: everything
/// under its root, a stand-in claude, no notifications and no update check. Nothing else differs.
struct LaunchEnvironment {
    /// Settings, saved windows, hook files and flows.
    var folder: AppSupportFolder
    /// Stand-ins for the home folder and `~/.claude`; `nil` uses the user's own.
    var homes: SandboxHomes?
    /// The program that stands in for claude; `nil` finds the user's claude.
    var fakeClaude: URL?
    /// False keeps agent notices inside the app: nothing reaches Notification Center.
    var postsNotifications: Bool
    /// False never asks GitHub for a newer release.
    var checksForUpdates: Bool

    /// The user's launch on the data folder `folder`.
    static func user(folder: AppSupportFolder) -> LaunchEnvironment {
        LaunchEnvironment(folder: folder, homes: nil, fakeClaude: nil, postsNotifications: true, checksForUpdates: true)
    }

    /// A scenario's launch: the data folder is `<root>/support`, the home folder `<root>/home`.
    static func scenario(root: URL, fakeClaude: URL) -> LaunchEnvironment {
        LaunchEnvironment(
            folder: AppSupportFolder(url: root.appending(path: "support", directoryHint: .isDirectory)),
            homes: SandboxHomes(root: root.appending(path: "home", directoryHint: .isDirectory)),
            fakeClaude: fakeClaude,
            postsNotifications: false,
            checksForUpdates: false
        )
    }

    /// The home folder: `~/` of the Location setting and the `~` Welcome shows.
    var home: URL {
        homes?.home ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// Claude Code's folder, `~/.claude`.
    var claudeHome: ClaudeHome {
        homes?.claude ?? ClaudeHome()
    }

    /// The worktree manager, whose `~/` is ``home``.
    func worktrees(git: any GitClient, runner: any ProcessRunner, shell: String) -> GitWorktreeManager {
        homes?.worktrees(git: git, runner: runner, shell: shell)
            ?? GitWorktreeManager(git: git, runner: runner, shell: shell)
    }

    /// The worktree inventory, which reads Claude Code's session registry in ``claudeHome``.
    func inventory(git: any GitClient) -> GitWorktreeInventory {
        homes?.inventory(git: git) ?? GitWorktreeInventory(git: git, claudeHome: ClaudeHome())
    }

    /// The reader of the user's own `statusLine` command in Claude Code's settings.
    var ownStatusLine: @Sendable () async -> String? {
        if let homes { return homes.ownStatusLine }
        return { await ClaudeHome().statusLineCommand() }
    }

    /// Finds the claude new agent tabs run.
    func claudeLocator(runner: any ProcessRunner) -> any ClaudeLocator {
        guard let fakeClaude else { return LoginShellClaudeLocator(runner: runner) }
        return HarnessLocator(claude: fakeClaude)
    }

    /// Posts agent notices; `playSound` plays their alert inside the app.
    func notifier(playSound: @escaping @Sendable () -> Void) -> any Notifier {
        postsNotifications ? UserNotifier(playSound: playSound) : HarnessNotifier()
    }
}
