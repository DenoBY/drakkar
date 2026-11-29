import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A run's hour counts the time the machine was awake: a Mac with its lid closed does not use it up asleep.
@Suite("A run's budget")
struct AutomationRunBudgetTests {
    @Test("From the moment it is taken on, only awake time counts")
    func awakeTimeOnly() {
        let clock = HandClock()
        let start = clock.now
        let now = Date()
        let run = AutomationRun(id: UUID(), automationID: UUID(), status: .running, startedAt: now)
        let budget = AutomationRunBudget(of: run, now: now) { clock.now - start }
        #expect(budget.remaining == AutomationRunner.runLimit)

        clock.advance(by: .seconds(600))
        #expect(budget.spent == .seconds(600))
        #expect(budget.remaining == .seconds(3000))
    }

    @Test("A run another process started counts whole the time until this one took it on")
    func takenOnLater() {
        let clock = HandClock()
        let start = clock.now
        let now = Date()
        let run = AutomationRun(id: UUID(), automationID: UUID(), status: .running, startedAt: now - 900)
        let budget = AutomationRunBudget(of: run, now: now) { clock.now - start }
        #expect(budget.spent == .seconds(900))

        clock.advance(by: .seconds(2700))
        #expect(budget.remaining == .zero)
    }
}
