import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation

/// Where one launch of the app keeps its data and which outside world it talks to.
///
/// The user's launch (``user(folder:)``) works on the user's own folders, claude and Notification
/// Center. An end-to-end scenario launches the same app with ``scenario(root:standIns:)``: everything
/// under its root, its shells on its own home folder, a stand-in claude, no notifications, no sounds, no update
/// check, and it never comes in front of the user's apps. Nothing else differs.
struct LaunchEnvironment {
    /// Settings, saved windows, hook files and flows.
    var folder: AppSupportFolder
    /// Stand-ins for the home folder and `~/.claude`; `nil` uses the user's own.
    var homes: SandboxHomes?
    var standIns: [AgentKind: URL] = [:]
    /// False keeps agent notices inside the app: nothing reaches Notification Center.
    var postsNotifications: Bool
    /// False never checks for a newer release.
    var checksForUpdates: Bool
    /// False never asks macOS to make the app active: a scenario runs behind the user's apps, their keys
    /// stay there, and switching between them never takes the key from its window and closes its menus.
    var activatesApp = true
    /// False keeps the speakers out of it, notices going on as ever: no notification sound and no terminal bell.
    var playsSounds = true
    var sinceLastInput: @Sendable () -> Duration = MacInput.sinceLast
    var nextInput: @Sendable () async -> Void = MacInput.next
    /// Variables set on the app's process before the shell environment is read, so the resolving shell
    /// and every pane's shell inherit them; empty for the user's launch.
    var processVariables: [String: String] = [:]
    /// Where a file deleted from a skill on Settings › Flows goes: the Finder's Trash, or a scenario's
    /// own folder, so it never lands in the user's.
    var flowTrash: FlowTrash = FileFlowStore.systemTrash
    /// Where this Mac's host moves what it takes off the disk — a file trashed in Files or Review, what a conflict's
    /// choice removes (Delete, Keep folder, Accept over an edit): the Finder's Trash, or a scenario's own folder.
    var gitTrash: DarwinPlatform.Trash = DarwinPlatform.finderTrash
    /// Where the values of connections go: the user's Keychain, or a scenario's memory.
    var connectionsKeychain: any KeychainStore = SystemKeychain.connections(interaction: .allowed)
    /// Where the passwords of the agents' proxies go: the user's Keychain, or a scenario's memory.
    var proxyKeychain: any KeychainStore = SystemKeychain.proxies(interaction: .allowed)
    var devicesKeychain: any KeychainStore = SystemKeychain.devices(interaction: .allowed)
    /// Where paired devices reach this Mac: `nil` for the real relay, a scenario's own rooms in memory.
    var relay: (any RelayNetwork)?
    /// How long a dialog that reads what it shows, such as Push, waits for it before it opens still reading.
    var dialogGrace = DialogOpening.grace
    var turnTimings = AgentTurnTimings()
    #if DEBUG
        /// The official build's version, updater and data folder as the website's pictures show them; `nil` shows the
        /// build it is.
        var officialLook: OfficialBuildLook?
        /// The updater a scenario plays an update with, and the version it says runs; `nil` for none.
        var playedUpdates: (updater: any AppUpdater, version: String)?
        /// The browser that takes the pages Drakkar opens, a sign-in's among them; `nil` for the user's browser.
        var browser: ScenarioBrowser?
        var idleLimit: ScenarioIdleLimit?
        var scenarioRelay: ScenarioRelay?
    #endif

    /// The user's launch on the data folder `folder`.
    static func user(folder: AppSupportFolder) -> LaunchEnvironment {
        LaunchEnvironment(folder: folder, homes: nil, postsNotifications: true, checksForUpdates: true)
    }

    #if DEBUG
        /// The data folder of a scenario's launch: `<root>/support`.
        nonisolated static func scenarioFolder(root: URL) -> AppSupportFolder {
            AppSupportFolder(url: root.appending(path: "support", directoryHint: .isDirectory))
        }

        /// A scenario's launch: the data folder is `<root>/support`, the home folder `<root>/home`.
        static func scenario(root: URL, standIns: [AgentKind: URL]) -> LaunchEnvironment {
            let home = root.appending(path: "home", directoryHint: .isDirectory)
            // Without a trailing slash, as a shell spells HOME.
            let homePath = root.appending(path: "home", directoryHint: .notDirectory).path(percentEncoded: false)
            let trash = FileFlowStore.trash(into: root.appending(path: "Trash", directoryHint: .isDirectory))
            let idleLimit = ScenarioIdleLimit()
            let relay = ScenarioRelay()
            return LaunchEnvironment(
                folder: scenarioFolder(root: root),
                homes: SandboxHomes(root: home),
                standIns: standIns,
                postsNotifications: false,
                checksForUpdates: false,
                activatesApp: false,
                playsSounds: false,
                sinceLastInput: { .zero },
                nextInput: {},
                // zsh reads its startup files and history from `ZDOTDIR`, the rest of the shell from `HOME`:
                // neither the user's rc files nor their history are touched. Panes run zsh whatever the developer's
                // login shell is: only zsh's startup file puts the scenario's `HOME` back after `login(1)` set the
                // user's. A subcommand the app starts must find this data folder: Foundation ignores `HOME`, and it
                // would run on the user's own.
                processVariables: [
                    "SHELL": "/bin/zsh",
                    "HOME": homePath,
                    "ZDOTDIR": homePath,
                    DrakkarEnvironment.supportFolder: scenarioFolder(root: root).url.path(percentEncoded: false),
                ],
                flowTrash: trash,
                gitTrash: { _ = try trash($0) },
                connectionsKeychain: ThrowawayKeychain(),
                proxyKeychain: ThrowawayKeychain(),
                devicesKeychain: ThrowawayKeychain(),
                relay: relay.network,
                // A dialog opens once read even on a Mac under load, as a scenario checks it never grows; the grace
                // itself is a unit test's.
                dialogGrace: .seconds(10),
                turnTimings: idleLimit.timings,
                idleLimit: idleLimit,
                scenarioRelay: relay
            )
        }
    #endif

    /// The updater and the version the app shows: `sparkle` and `version`, or those of ``officialLook`` or
    /// ``playedUpdates``.
    func updater(sparkle: (any AppUpdater)?, version: String) -> (updater: (any AppUpdater)?, version: String) {
        #if DEBUG
            if let officialLook { return (officialLook.makeUpdater(), officialLook.version) }
            if let playedUpdates { return playedUpdates }
        #endif
        return (sparkle, version)
    }

    /// What opens a page in the browser: `system`, or the scenario's ``browser``.
    func openInBrowser(system: @escaping @Sendable (URL) async -> Bool) -> @Sendable (URL) async -> Bool {
        #if DEBUG
            if let browser { return { await browser.open($0) } }
        #endif
        return system
    }

    /// The home folder: `~/` of the Location setting and the `~` Welcome shows.
    var home: URL {
        homes?.home ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// The worktree manager, whose `~/` is ``home``.
    func worktrees(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        maker: any WorkspaceMaker,
        scripts: any WorkspaceScripts,
        remover: any WorkspaceRemover
    ) -> GitWorktreeManager {
        homes?.worktrees(
            git: git,
            workspaceSettings: workspaceSettings,
            maker: maker,
            scripts: scripts,
            remover: remover
        )
            ?? GitWorktreeManager(
                git: git,
                workspaceSettings: workspaceSettings,
                maker: maker,
                scripts: scripts,
                remover: remover
            )
    }

    /// Finds the language servers of Files and Settings › Languages: the user's `lsp.json` and caches in
    /// their Library, a scenario's inside its data folder.
    var languageServerLocator: LanguageServerLocator {
        homes == nil ? .standard() : .inside(folder, home: home)
    }

    /// Posts macOS notifications; `playSound` plays their sounds inside the app.
    ///
    /// A launch of the bare binary, outside an `.app`, posts none: the notification center would trap in it.
    func notifier(playSound: @escaping @Sendable (NotificationSound) -> Void) -> any Notifier {
        let notifier = UserNotifier.forLaunch(posts: postsNotifications, playSound: playSound)
        (notifier as? UserNotifier)?.handleClicks()
        return notifier
    }

    /// What plays a notification's sound, in the window and as the preview in Settings › Notifications: `play`,
    /// or nothing for a launch that plays no sounds.
    func playSound(
        with play: @escaping @MainActor (NotificationSound) -> Void
    ) -> @MainActor (NotificationSound) -> Void {
        guard playsSounds else { return { _ in } }
        return play
    }
}
