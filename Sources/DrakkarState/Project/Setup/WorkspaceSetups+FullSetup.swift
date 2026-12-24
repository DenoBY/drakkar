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
    /// They are the user's own, or allowed exactly as they are now, with none waiting for Allow in the place of the
    /// user's and not skipped. An agent's request (``asked``) holds none of them back.
    package var runsWithoutAsking: Bool {
        !waitsForNewText && !isSkipped && (approvable == nil || isApproved)
    }

    /// True when a text the user did not type waits for Allow in the place of theirs, which holds the commands back.
    package var waitsForNewText: Bool { pending != nil }
}

extension WorkspaceSetups {
    /// Run full setup in a workspace row's menu, and Run again on the Full setup failed and Full setup
    /// stopped strips: runs the project's full setup in the workspace while its agent runs on.
    ///
    /// Nothing runs while ``fullSetupBlock(at:)`` gives a reason. Commands the user did not allow as
    /// they are now are asked about first ("Run this setup?"): Run runs the full setup, Skip nothing.
    package func runFullSetup(in path: URL) async {
        await settings.reload()
        let key = PathKey.normalized(path)
        guard model.workspaces.contains(where: { PathKey.normalized($0.path) == key }), fullSetupBlock(at: path) == nil
        else { return }
        let settings = settings.snapshot()
        guard let command = settings.start(.fullSetup) else { return }
        if let commands = command.approvable, command.request != nil || !settings.runsWithoutAsking {
            let agent = Self.nextAgent(of: delegate?.workspace(at: path))
            askApproval(
                command.text,
                commands: commands,
                origin: command.origin,
                for: SetupWaiter(workspace: path, agent: agent, startsAgent: false, runs: .fullSetup)
            )
            return
        }
        guard markFullSetupRunning(at: path) else { return }
        await runFullSetup(in: path, asksApproval: true)
    }
}
