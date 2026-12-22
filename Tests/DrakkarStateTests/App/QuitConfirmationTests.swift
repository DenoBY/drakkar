import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Quit Drakkar?")
struct QuitConfirmationTests {
    private func confirmation(_ harness: Harness, _ dialogs: Dialogs) -> QuitConfirmation {
        let updates = AppUpdates(updater: FakeUpdater(), currentVersion: "0.1.0", app: harness.store)
        let quit = QuitConfirmation(app: harness.store, updates: updates)
        quit.dialogs = dialogs
        return quit
    }

    private func workPastTheThreshold(in harness: Harness) -> ActivityHandle {
        let activities = harness.store.activities
        let handle = activities.begin("Copying", on: .thisMac, by: .user, afterQuit: .startsOver)
        for activity in activities.activities { activities.update(activity.id) { $0.isDue = true } }
        return handle
    }

    @Test("With nothing running the app quits without a question")
    func quietQuit() async {
        let harness = Harness()
        let dialogs = Dialogs()
        #expect(confirmation(harness, dialogs).confirm(asking: []) { _ in } == .quit)
        #expect(dialogs.questions.isEmpty)
    }

    @Test("A running task asks; Cancel stays, Quit with Don't ask again saves it before the app goes")
    func asksAndRemembers() async throws {
        let harness = Harness()
        let dialogs = Dialogs()
        let quit = confirmation(harness, dialogs)
        let handle = workPastTheThreshold(in: harness)
        defer { handle.end() }
        var answers: [Bool] = []
        #expect(quit.confirm(asking: []) { answers.append($0) } == .asking)
        let question = try #require(dialogs.questions.first)
        #expect(question.tasks.map(\.title) == ["Copying"])
        dialogs.answer?(.stay)
        #expect(answers == [false])
        #expect(harness.store.settings.askBeforeQuitWhileWorking)

        #expect(quit.confirm(asking: []) { answers.append($0) } == .asking)
        dialogs.answer?(.quit(asksAgain: false))
        #expect(await eventually { answers == [false, true] })
        #expect(!harness.store.settings.askBeforeQuitWhileWorking)
        #expect(quit.confirm(asking: []) { answers.append($0) } == .quit)
        #expect(dialogs.questions.count == 2)
    }

    @Test("A window's question answered to stay ends the quit before its own question")
    func firstQuestionStays() async {
        let harness = Harness()
        let dialogs = Dialogs()
        let quit = confirmation(harness, dialogs)
        let handle = workPastTheThreshold(in: harness)
        defer { handle.end() }
        var answers: [Bool] = []
        #expect(quit.confirm(asking: [{ false }]) { answers.append($0) } == .asking)
        #expect(await eventually { answers == [false] })
        #expect(dialogs.questions.isEmpty)
    }
}

@MainActor
private final class Dialogs: QuitDialogs {
    private(set) var questions: [QuitQuestion] = []
    private(set) var answer: ((QuitAnswer) -> Void)?

    func ask(_ question: QuitQuestion, _ answer: @escaping (QuitAnswer) -> Void) -> QuitDecision {
        questions.append(question)
        self.answer = answer
        return .asking
    }
}
