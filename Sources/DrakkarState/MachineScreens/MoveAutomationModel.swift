import DrakkarModel
import Foundation
import Observation

/// What an automation takes to another machine, as the machines told.
package struct AutomationMoveFacts: Hashable, Sendable {
    package var automation: String
    package var from: String
    package var to: String
    /// Its runs so far: their history moves too.
    package var runs = 0
    /// The project it reads has no place on the target: the move clones it first.
    package var cloneProject: String?
    /// The bytes it sends, as the user reads them.
    package var size = ""
    /// The target is a server without systemd: it runs the automation only while its host is up.
    package var targetWithoutSystemd = false
    package var blocker: MoveBlocker?

    package init(automation: String, from: String, to: String) {
        self.automation = automation
        self.from = from
        self.to = to
    }
}

/// A step of an automation's move, in its order.
package enum AutomationMoveStep: Hashable, Sendable {
    case clone, send, importing, deleteOnSource
}

/// What moving an automation asks of the machines.
@MainActor
package protocol AutomationMoving: AnyObject {
    func move()
    func cancel()
    func retry()
    func resolve(_ blocker: MoveBlocker)
    /// Add to <machine>… with its other ways than a clone from origin.
    func addOtherWays()
}

/// Move <automation>: Where to run changed to another machine.
@Observable
@MainActor
package final class MoveAutomationModel: MoveSheetModel {
    package enum Stage: Equatable {
        case review
        case moving
        /// Nothing changed: why.
        case failed(String)
    }

    package private(set) var facts: AutomationMoveFacts
    package private(set) var stage = Stage.review
    package private(set) var progress: [AutomationMoveStep: InstallItem.Progress] = [:]
    @ObservationIgnored private let mover: any AutomationMoving
    /// Runs once the sheet should go: Cancel, Close, the automation moved.
    @ObservationIgnored private let closed: () -> Void

    package init(facts: AutomationMoveFacts, mover: any AutomationMoving, closed: @escaping () -> Void) {
        self.facts = facts
        self.mover = mover
        self.closed = closed
    }

    /// Takes the sheet down.
    package func onClose() {
        closed()
    }

    /// The steps the move takes, the clone only when it is needed.
    package var steps: [AutomationMoveStep] {
        (facts.cloneProject != nil ? [.clone] : []) + [.send, .importing, .deleteOnSource]
    }

    /// The machines told more of the move, such as its runs or its size.
    package func update(_ facts: AutomationMoveFacts) {
        self.facts = facts
    }

    /// What blocked the move was solved at once, as Turn on sync does: the blocker goes and the move starts.
    package func unblocked() {
        facts.blocker = nil
        press(.confirm)
    }

    /// A step began: the steps before it are done.
    package func started(_ step: AutomationMoveStep) {
        progress[step] = .running(0)
        for earlier in steps.prefix(while: { $0 != step }) { progress[earlier] = .done }
    }

    /// The move failed and nothing changed: why.
    package func failed(_ reason: String) {
        stage = .failed(reason)
    }

    /// The target took it: the sheet goes, the tree shows it there.
    package func moved() {
        onClose()
    }

    /// A button or link of the sheet.
    package func press(_ action: MoveSheetAction) {
        switch action {
        case .confirm, .retry:
            guard facts.blocker == nil else { return }
            stage = .moving
            progress = [:]
            if action == .retry { mover.retry() } else { mover.move() }
        case .cancel:
            if stage == .moving { mover.cancel() }
            onClose()
        case .close:
            onClose()
        case .blockerLink:
            if let blocker = facts.blocker { mover.resolve(blocker) }
        case .link:
            mover.addOtherWays()
        case .toggleCheck:
            break
        }
    }

    /// What the sheet shows at the stage the move is at.
    package var sheet: MoveSheet {
        var sheet = MoveSheet(title: "Move \(facts.automation)", route: "\(facts.from) → \(facts.to)")
        sheet.intro =
            "Its folder, prompt, skills, `data/`, schedule, Allow and run history move. It's deleted on \(facts.from) "
            + "once \(facts.to == "This Mac" ? "this Mac" : "the server") confirms. "
            + (facts.to == "This Mac"
                ? "On this Mac it runs while Drakkar is closed and needs the Mac on."
                : facts.targetWithoutSystemd
                    ? AutomationMachines.withoutSystemd(on: facts.to) : "On a server it runs while this Mac is off.")
        switch stage {
        case .review, .failed:
            sheet.heading = "Moves to \(facts.to)"
            if let blocker = facts.blocker {
                switch blocker {
                case .noSpace(let free, let needed):
                    sheet.blocker = .init(
                        text: "\(facts.to) has \(free) free; the move needs about \(needed).",
                        link: "Open terminal on \(facts.to)"
                    )
                case .offline(let since):
                    sheet.blocker = .init(text: "\(facts.to) is offline since \(since).", link: "Reconnect")
                case .signedOut(let agent):
                    sheet.blocker = .init(
                        text: "\(agent.displayName)'s sign-in on \(facts.to) expired.",
                        link: "Sign in again…"
                    )
                case .signedOutHere(let agent):
                    sheet.blocker = .init(
                        text: "\(agent.displayName) isn't signed in on \(facts.to).",
                        link: "Retry",
                        command: agent.signInCommand
                    )
                case .notInstalled(let agent):
                    sheet.blocker = .init(text: MoveBlocker.missing(agent, on: facts.to), link: "Install…")
                case .notInstalledHere(let agent):
                    sheet.blocker = .init(text: MoveBlocker.missing(agent, on: facts.to), link: "Retry")
                case .connectionsOff:
                    sheet.blocker = .init(
                        text: MoveBlocker.connectionsOffText(facts.to),
                        link: "Turn on sync",
                        note: MoveBlocker.connectionsOffNote(facts.to)
                    )
                }
            }
            if let project = facts.cloneProject {
                sheet.lines.append(.init("Clone \(project) to \(facts.to)", icon: .clone, detail: "from origin"))
                sheet.link = "Other ways to add \(project)…"
            }
            sheet.lines.append(
                .init(facts.automation, icon: .automation, detail: plural(facts.runs, "run"))
            )
            if case .failed(let reason) = stage {
                sheet.problem = .init(
                    reason: "Couldn't move: \(reason)",
                    after: "Nothing changed: \(facts.automation) stays on \(facts.from) and runs as usual.",
                    boxed: true
                )
            }
            let primary =
                stage != .review
                ? "Try again"
                : facts.cloneProject.map { "Add \($0) and move" } ?? "Move to \(facts.to)"
            sheet.hints = facts.cloneProject == nil ? [KeyHint("↵", "move"), KeyHint("Esc", "cancel")] : []
            sheet.buttons = [
                .init(title: "Cancel", kind: .secondary, action: .cancel),
                .init(
                    title: primary,
                    kind: .primary,
                    isEnabled: facts.blocker == nil,
                    action: stage == .review ? .confirm : .retry
                ),
            ]
        case .moving:
            sheet.steps = steps.map { step in
                var item: InstallItem =
                    switch step {
                    case .clone: InstallItem("Clone \(facts.cloneProject ?? "") to \(facts.to)", detail: "from origin")
                    case .send: InstallItem("Send to \(facts.to)", detail: facts.size)
                    case .importing: InstallItem("Import on \(facts.to)")
                    case .deleteOnSource: InstallItem("Delete on \(facts.from)")
                    }
                item.progress = progress[step] ?? .waiting
                return item
            }
            sheet.footnote = "Nothing changes on \(facts.from) until \(facts.to) confirms"
            sheet.buttons = [.init(title: "Cancel", kind: .secondary, action: .cancel)]
        }
        return sheet
    }
}
