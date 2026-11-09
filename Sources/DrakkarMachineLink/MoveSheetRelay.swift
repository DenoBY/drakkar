import DrakkarProtocol
import DrakkarUI
import Foundation

/// Tells the Move sheet of a workspace where its `WorkspaceMove` is: each `MoveProgress` as the step it runs, and
/// how the move ended.
///
/// Stopping the agent, cloning the project and the setup after the move are the window's steps, not the move's: it
/// tells the sheet of them itself.
package final class MoveSheetRelay {
    private weak var model: MoveWorkspaceModel?
    private let from: String
    private let to: String
    /// The step running now.
    private var current: MoveStep?
    /// The share of the workspace sent, for where a dropped connection left it.
    private var sent: Double = 0

    /// Creates the relay of one sheet.
    ///
    /// - Parameters:
    ///   - model: The sheet's model.
    ///   - from: The machine the workspace leaves, as the user names it.
    ///   - to: The machine it moves to.
    package init(model: MoveWorkspaceModel, from: String, to: String) {
        self.model = model
        self.from = from
        self.to = to
    }

    /// A step of the move began or went on.
    package func report(_ progress: MoveProgress) {
        switch progress {
        case .checking: break
        case .updatingClaude: start(.updateClaude)
        case .packing: start(.send)
        case .sending(.workspace, let done, let total):
            sent = total > 0 ? Double(done) / Double(total) : 1
            start(.send, share: sent)
        // The agent's sessions go after the workspace, into the target's Claude Code.
        case .sending(.sessions, let done, let total):
            start(.importing, share: total > 0 ? Double(done) / Double(total) : 1)
        case .verifying: start(.verify)
        case .switching: start(.switchOver)
        case .cleaningUp: start(.cleanUp)
        }
    }

    /// The workspace is on the target.
    package func moved() {
        model?.moved()
    }

    /// The move did not happen, did not finish, or left the source's copy.
    package func failed(_ failure: MoveFailure) {
        guard let model else { return }
        let step = current ?? .send
        switch failure {
        case .source(let error):
            model.failed(step, reason: "\(from) stopped the move.", output: error.words)
        case .target(let error):
            model.failed(step, reason: "\(to) stopped the move.", output: error.words)
        case .claudeNotUpdated(let version, let failure):
            model.failed(
                .updateClaude,
                reason: "Claude Code \(version) could not be installed on \(to).",
                output: failure?.words
            )
        case .claudeSignedOut:
            model.failed(step, reason: "Claude isn't signed in on \(to): the agent can't go on there.")
        case .noSpace(let needed, let free):
            model.failed(
                .send,
                reason: "\(to) has \(Self.size(free)) free; the move needs about \(Self.size(needed))."
            )
        case .interrupted:
            if step == .send {
                model.lost(at: Int((sent * 100).rounded()))
            } else {
                model.failed(step, reason: "A machine was not reached again in time: Retry goes on from here.")
            }
        case .notReleased(_, let error):
            model.movedButKept(error.words)
        }
    }

    private func start(_ step: MoveStep, share: Double = 0) {
        current = step
        model?.started(step, share: share)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
