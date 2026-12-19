import DrakkarModel
import DrakkarServices
import Foundation

/// Why Run full setup cannot run in a workspace now.
///
/// The full setup only brings a ready light workspace to the full one: not while its setup runs, nor
/// after it failed, was stopped or skipped.
package enum FullSetupBlock: Sendable, Hashable {
    /// The workspace is still being created.
    case creating
    /// The workspace is being deleted.
    case deleting
    /// Its full setup runs already.
    case running
    /// Its setup runs, or waits for "Run this setup?".
    case setupRunning
    case setupFailed
    case setupStopped
    /// Its setup was skipped, or appeared after the workspace was made without one.
    case setupSkipped

    /// The reason in a few words, as a disabled menu item shows it: `setup failed`.
    package var reason: String {
        switch self {
        case .creating: "creating"
        case .deleting: "deleting"
        case .running: "running"
        case .setupRunning: "setup running"
        case .setupFailed: "setup failed"
        case .setupStopped: "setup stopped"
        case .setupSkipped: "setup skipped"
        }
    }
}

extension WorkspaceSettingsSnapshot {
    /// True when the commands may run without asking.
    ///
    /// They are the user's own, or allowed exactly as they are now, with no new text waiting for Allow and
    /// not skipped. A command waiting to go still runs.
    package var runsWithoutAsking: Bool {
        !waitsForNewText && !isSkipped && (approvable == nil || isApproved)
    }

    /// True when a new text waits for Allow, which holds the commands back; what waits to go does not.
    package var waitsForNewText: Bool { pending?.hasNewText == true }
}

extension ProjectStore {
    /// The project's full setup when it may run without asking, `nil` without one or while it waits for
    /// Allow or "Run this setup?".
    var allowedFullSetup: String? {
        let settings = workspaceSettings()
        return settings.runsWithoutAsking ? settings.fullSetup : nil
    }

    /// Run full setup in a workspace row's menu, and Run again on the Full setup failed and Full setup
    /// stopped strips: runs the project's full setup in the workspace while its agent runs on.
    ///
    /// Nothing runs while ``WorkspaceSetups/fullSetupBlock(at:)`` gives a reason. Commands the user did not allow as
    /// they are now are asked about first ("Run this setup?"): Run runs the full setup, Skip nothing.
    package func runFullSetup(in path: URL) async {
        await reloadWorkspaceSettings()
        let key = PathKey.normalized(path)
        guard workspaces.contains(where: { PathKey.normalized($0.path) == key }), setups.fullSetupBlock(at: path) == nil
        else { return }
        let settings = workspaceSettings()
        guard let command = settings.fullSetup else { return }
        if let commands = settings.approvable, !settings.runsWithoutAsking {
            let agent = workspace(at: path)?.lastAgent ?? .defaultAgent
            setups.askApproval(
                command,
                commands: commands,
                origin: settings.origin,
                for: SetupWaiter(workspace: path, agent: agent, startsAgent: false, runs: .fullSetup)
            )
            return
        }
        guard setups.markFullSetupRunning(at: path) else { return }
        await setups.runFullSetup(in: path, asksApproval: true)
    }
}
