import DrakkarModel
import Foundation

/// A home folder and a Claude Code folder under one root, for debug harnesses on real git.
///
/// The services' defaults are the user's own `~/.drakkar` and `~/.claude`: a `~/` Location puts
/// workspaces and the worktree trash there, the trash sweep purges there, and the Claude registry and
/// settings are read from there. A harness takes its services from here, so none of that leaves its root.
package struct SandboxHomes: Sendable {
    /// Stands for the user's home folder: a Location starting with `~/` resolves under it.
    package let home: URL
    /// Stands for `~/.claude`.
    package let claude: ClaudeHome

    /// Homes inside `root`, a folder the harness owns; nothing is created until something writes there.
    package init(root: URL) {
        home = root
        claude = ClaudeHome(root: root.appending(path: "claude", directoryHint: .isDirectory))
    }

    /// A worktree manager whose `~/` is ``home``; `teardowns` keeps the teardowns readied for the purge.
    package func worktrees(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        maker: any WorkspaceMaker,
        runner: any ProcessRunner,
        shell: String,
        teardowns: TrashTeardownLedger = TrashTeardownLedger(file: nil)
    ) -> GitWorktreeManager {
        GitWorktreeManager(
            git: git,
            workspaceSettings: workspaceSettings,
            maker: maker,
            runner: runner,
            shell: shell,
            home: home,
            teardowns: teardowns
        )
    }

    /// An inventory that reads the session registry of ``claude``.
    package func inventory(git: any GitClient) -> GitWorktreeInventory {
        GitWorktreeInventory(git: git, probes: AgentAdapters.copyProbes(claudeHome: claude), home: home)
    }

    /// The reader of the `statusLine` command in the settings of the sandbox's Claude Code folder.
    ///
    /// It goes to the `statusLineCommand` of the harness's `ClaudeAdapter`.
    package var ownStatusLine: @Sendable () async -> String? {
        let claude = claude
        return { await claude.statusLineCommand() }
    }
}
