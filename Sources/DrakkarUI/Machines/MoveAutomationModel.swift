import Foundation
import Observation

/// What an automation takes to another machine, as the machines told.
package struct AutomationMoveFacts: Hashable, Sendable {
    package var automation: String
    package var from: String
    package var to: String
    /// Its runs so far: their history moves too.
    package var runs = 0
    /// A run under way and when it started: the move waits for its end.
    package var runningSince: String?
    /// The project it reads has no place on the target: the move clones it first.
    package var cloneProject: String?
    /// The bytes it sends, as the user reads them.
    package var size = ""
    package var blocker: MoveBlocker?

    package init(automation: String, from: String, to: String) {
        self.automation = automation
        self.from = from
        self.to = to
    }
}

/// A step of an automation's move, in its order.
package enum AutomationMoveStep: Hashable, Sendable {
    case waitForRun, clone, send, importing, deleteOnSource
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
    @ObservationIgnored package var onClose: () -> Void = {}
    @ObservationIgnored private let mover: any AutomationMoving

    package init(facts: AutomationMoveFacts, mover: any AutomationMoving) {
        self.facts = facts
        self.mover = mover
    }

    /// The steps the move takes, waiting for a run and the clone only when they are needed.
    package var steps: [AutomationMoveStep] {
        var steps: [AutomationMoveStep] = []
        if facts.runningSince != nil { steps.append(.waitForRun) }
        if facts.cloneProject != nil { steps.append(.clone) }
        return steps + [.send, .importing, .deleteOnSource]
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
                : "On a server it runs while this Mac is off.")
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
                case .signedOut:
                    sheet.blocker = .init(text: "Claude's sign-in on \(facts.to) expired.", link: "Sign in again…")
                }
            }
            if let since = facts.runningSince {
                sheet.lines.append(.init("Wait for the run to end", icon: .play, detail: "started \(since)"))
            }
            if let project = facts.cloneProject {
                sheet.lines.append(.init("Clone \(project) to \(facts.to)", icon: .update, detail: "from origin"))
                sheet.link = "Other ways to add \(project)…"
            }
            sheet.lines.append(
                .init(facts.automation, icon: .ring, detail: "\(facts.runs) run\(facts.runs == 1 ? "" : "s")")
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
                : facts.cloneProject.map { "Add \($0) and move" }
                    ?? (facts.runningSince != nil ? "Move when the run ends" : "Move to \(facts.to)")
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
                    case .waitForRun:
                        InstallItem("Wait for the run to end", detail: facts.runningSince.map { "started \($0)" } ?? "")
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
