import DrakkarModel
import Foundation

/// What the quit confirmation decided.
package enum QuitDecision: Sendable {
    case quit
    case stay
    /// A dialog is open; its answer comes later.
    case asking
}

package struct QuitQuestion {
    package var places: [BusyPlace]
    package var note: String?
    package var tasks: [Activity]
}

package enum QuitAnswer: Sendable, Hashable {
    case stay
    /// Quit; `asksAgain` is false with Don't ask again.
    case quit(asksAgain: Bool)
}

@MainActor
package protocol QuitApp: UpdateWindowApp {
    func stopAskingBeforeQuit() async
}

extension AppStore: QuitApp {
    package func stopAskingBeforeQuit() async { await appSettings.stopAskingBeforeQuit() }
}

@MainActor
package protocol QuitDialogs: AnyObject {
    /// Asks `question`.
    ///
    /// - Returns: The decision when it is known at once; `.asking` when `answer` gets it later.
    func ask(_ question: QuitQuestion, _ answer: @escaping (QuitAnswer) -> Void) -> QuitDecision
}

/// The questions of a quit: those of the windows first, then the Quit Drakkar dialog while agents work or background
/// activities run.
@MainActor
package final class QuitConfirmation {
    private let app: any QuitApp
    private let updates: AppUpdates
    package weak var dialogs: (any QuitDialogs)?

    package init(app: any QuitApp, updates: AppUpdates) {
        self.app = app
        self.updates = updates
    }

    /// Asks the questions of a quit in turn: `first`, such as "Discard changes?" of Workspace settings cards with
    /// edits, then ``confirm(_:)``; the first answer to stay ends it.
    ///
    /// - Parameters:
    ///   - first: The questions before the quit confirmation, each true to go on.
    ///   - answer: Gets true to quit, false to stay, when a question is a dialog in a window.
    /// - Returns: The decision when it is known at once; `.asking` when `answer` will get it later.
    package func confirm(
        asking first: [() async -> Bool],
        _ answer: @escaping (Bool) -> Void
    ) -> QuitDecision {
        Self.confirm(asking: first, then: { [weak self] in self?.confirm($0) ?? .quit }, answer)
    }

    package static func confirm(
        asking first: [() async -> Bool],
        then confirm: @escaping (@escaping (Bool) -> Void) -> QuitDecision,
        _ answer: @escaping (Bool) -> Void
    ) -> QuitDecision {
        guard !first.isEmpty else { return confirm(answer) }
        Task { @MainActor in
            for question in first where !(await question()) {
                answer(false)
                return
            }
            tell(confirm(answer), to: answer)
        }
        return .asking
    }

    /// Asks before quitting while agents work or background activities run, when Settings says so.
    ///
    /// - Parameter answer: Gets true to quit, false to stay, when the question is a dialog in a window.
    /// - Returns: The decision when it is known at once; `.asking` when `answer` will get it later.
    package func confirm(_ answer: @escaping (Bool) -> Void) -> QuitDecision {
        // Restart to update asked about the busy agents already.
        guard app.settings.askBeforeQuitWhileWorking, !updates.isRestarting else { return .quit }
        guard app.hasAgentCopies else { return ask(answer) }
        // Whose work runs in the agents' copies takes a look at the processes: first that, but not for long.
        Task { @MainActor [weak self] in
            guard let self else {
                answer(true)
                return
            }
            await app.refreshWorkingCopies(timeout: .seconds(1))
            Self.tell(ask(answer), to: answer)
        }
        return .asking
    }

    private static func tell(_ decision: QuitDecision, to answer: (Bool) -> Void) {
        switch decision {
        case .quit: answer(true)
        case .stay: answer(false)
        case .asking: break
        }
    }

    private func ask(_ answer: @escaping (Bool) -> Void) -> QuitDecision {
        guard app.shouldConfirmQuit, let dialogs else { return .quit }
        let question = QuitQuestion(
            places: app.busyPlaces,
            note: app.workingCopiesNote,
            tasks: app.activities.running
        )
        return dialogs.ask(question) { [weak self] picked in
            switch picked {
            case .stay: answer(false)
            case .quit(let asksAgain):
                guard let self, !asksAgain else {
                    answer(true)
                    return
                }
                Task {
                    await self.app.stopAskingBeforeQuit()
                    answer(true)
                }
            }
        }
    }
}
