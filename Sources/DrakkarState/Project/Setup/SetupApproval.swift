import DrakkarModel
import Foundation

/// A workspace waiting for the answer to "Run this setup?"; its agent starts after it.
package struct SetupWaiter: Sendable, Hashable {
    package var workspace: URL
    package var agent: AgentKind
    /// False for Run setup now in a workspace whose agent already runs: the answer starts no agent.
    package var startsAgent = true
    /// What Run runs there: the setup, or the full setup for Run full setup; never the teardown.
    package var runs: PendingWorkspaceCommands.Command = .setup
    /// True for a workspace whose machine runs the setup and starts the agent itself once the answer reaches it with
    /// the Mac's settings, as a server's agent's child: the window runs and starts nothing there.
    package var startsOnHost = false
}

/// A setup the user did not type waiting for "Run this setup?", with every workspace that waits for the answer.
///
/// One question stands for one exact set of commands: workspaces made while it is open with the
/// same commands join it, and its answer covers them all.
package struct SetupApproval: Sendable, Hashable {
    /// The first workspace that asked; the dialog names it.
    package var workspace: URL
    package var command: String
    /// The commands the question shows; Run approves exactly this text.
    package var commands: WorkspaceCommands
    package var agent: AgentKind
    /// False for Run setup now in a workspace whose agent already runs: the answer starts no agent.
    package var startsAgent = true
    /// What Run runs in ``workspace``: the setup, or the full setup for Run full setup.
    package var runs: PendingWorkspaceCommands.Command = .setup
    /// True when the machine of ``workspace`` runs the setup and starts the agent itself (``SetupWaiter/startsOnHost``).
    package var startsOnHost = false
    /// Who wrote the commands: the repository's file, an agent, the file they were moved from, or the
    /// user who allowed them on this Mac.
    package var origin: SetupOrigin = .repository
    /// Files under `.drakkar/workspace/` that differ from what the user approved last, for "Changed since you
    /// approved".
    package var changedFiles: [String] = []
    /// Workspaces that asked the same question after the first, in order.
    package var alsoWaiting: [SetupWaiter] = []

    /// Whether the question waits for the workspace at `path`, first or after.
    func asks(about path: URL) -> Bool {
        let key = PathKey.normalized(path)
        return PathKey.normalized(workspace) == key || alsoWaiting.contains { PathKey.normalized($0.workspace) == key }
    }

    /// The id the dialog answers with.
    package var hash: String { commands.hash }

    /// Every workspace the answer covers, the first one first.
    package var waiting: [SetupWaiter] {
        [
            SetupWaiter(
                workspace: workspace,
                agent: agent,
                startsAgent: startsAgent,
                runs: runs,
                startsOnHost: startsOnHost
            )
        ] + alsoWaiting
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
        approval.runs = next.runs
        approval.startsOnHost = next.startsOnHost
        return approval
    }
}
