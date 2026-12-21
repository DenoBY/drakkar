import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation

/// Tells the Move sheet of a workspace where its `WorkspaceMove` is: each `MoveProgress` as the step it runs, and
/// how the move ended.
///
/// Stopping the agent, cloning the project and the setup after the move are the window's steps, not the move's: it
/// tells the sheet of them itself.
package final class MoveSheetRelay {
    private weak var model: MoveWorkspaceModel?
    /// The agent that moves with the workspace.
    private let agent: AgentKind
    private let from: String
    private let to: String
    /// The step running now.
    private var current: MoveStep?

    /// The target's agent's version, which an update of it starts from; `nil` when it has none or did not tell.
    private let targetVersion: String?

    /// Creates the relay of one sheet.
    ///
    /// - Parameters:
    ///   - model: The sheet's model.
    ///   - agent: The agent that moves with the workspace.
    ///   - from: The machine the workspace leaves, as the user names it.
    ///   - to: The machine it moves to.
    ///   - targetVersion: The version of the agent of the machine it moves to, as it told it.
    package init(model: MoveWorkspaceModel, agent: AgentKind, from: String, to: String, targetVersion: String? = nil) {
        self.model = model
        self.agent = agent
        self.from = from
        self.to = to
        self.targetVersion = targetVersion
    }

    /// A step of the move began or went on.
    package func report(_ progress: MoveProgress) {
        switch progress {
        case .checking: break
        case .updatingAgent(let version):
            // The step shows only on a move that needs it, with the versions it goes between.
            let update = VersionChange(agent: agent, from: targetVersion ?? "", to: version.description)
            change { $0.agentUpdate = update }
            start(.updateAgent)
        case .packing: start(.send)
        case .sending(.workspace, let done, let total):
            change { $0.size = Self.sendLine(sent: done, total: total) }
            start(.send, share: total > 0 ? Double(done) / Double(total) : 1)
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
            model.failed(step, reason: "\(from) stopped the move.", output: ErrorText.of(error))
        case .target(let error):
            model.failed(step, reason: "\(to) stopped the move.", output: ErrorText.of(error))
        case .agentNotUpdated(let version, let failure) where failure.failure == nil && failure.command != nil:
            // An installer of the user's own keeps that Claude Code: the user runs its update, then Retry.
            model.failed(
                .updateAgent,
                reason: "Run this on \(to) to bring \(agent.productName) to \(version), then Retry.",
                output: failure.command
            )
        case .agentNotUpdated(let version, let failure):
            let said = [failure.command, failure.failure.map(ErrorText.of)].compactMap(\.self).joined(separator: "\n")
            model.failed(
                .updateAgent,
                reason: "\(agent.productName) \(version) could not be installed on \(to).",
                output: said.isEmpty ? nil : said
            )
        case .agentSignedOut:
            model.failed(step, reason: "\(agent.displayName) isn't signed in on \(to): the agent can't go on there.")
        case .noSpace(let needed, let free):
            model.failed(
                .send,
                reason: "\(to) has \(Self.size(free)) free; the move needs about \(Self.size(needed))."
            )
        case .interrupted:
            // The move waited for the machine and gave up: both journals keep it, and Retry goes on from there.
            model.failed(step, reason: "A machine was not reached again in time: Retry goes on from here.")
        case .notReleased(_, let error):
            model.movedButKept(ErrorText.of(error))
        }
    }

    private func change(_ edit: (inout MoveFacts) -> Void) {
        guard let model else { return }
        var facts = model.facts
        edit(&facts)
        model.update(facts)
    }

    /// `2.1 of 3.5 MB` while the bytes go, `3.5 MB` once they all went.
    static func sendLine(sent: UInt64, total: UInt64) -> String {
        sent >= total ? size(Int64(clamping: total)) : PlaceAdder.sendLine(sent: sent, total: total, perSecond: nil)
    }

    private func start(_ step: MoveStep, share: Double = 0) {
        current = step
        model?.started(step, share: share)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
