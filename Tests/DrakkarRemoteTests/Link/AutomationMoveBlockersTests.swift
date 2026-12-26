import DrakkarModel
import DrakkarState
import DrakkarTestSupport
import Testing

@testable import DrakkarMachineLink

/// The sheet of an automation's move follows what the machines tell of its target while it waits for Move: Reconnect
/// or Sign in again… lifts the blocker it opened with, and a target lost meanwhile sets one.
@MainActor
@Suite(.hangGuard)
struct AutomationMoveBlockersTests {
    final class Mover: AutomationMoving {
        var moves = 0

        func move() { moves += 1 }
        func cancel() {}
        func retry() {}
        func resolve(_ blocker: MoveBlocker) {}
        func addOtherWays() {}
    }

    /// The sheet of a test, how often its follower read the machines and how often a blocker lifted.
    struct Sheet {
        final class Counts {
            var reads = 0
            var lifted = 0
        }

        var model: MoveAutomationModel
        var follower: AutomationMoveBlockers
        var counts: Counts
    }

    private let machines = MachinesModel(
        thisMac: MachineSummary(name: "This Mac", address: "MacBook", kind: .thisMac),
        servers: [MachineSummary(name: "dev-1", address: "deploy@dev-1", health: .offline(since: "14:02"))]
    )

    private func health(_ health: MachineHealth) {
        machines.servers[0].health = health
    }

    /// The sheet of a move to dev-1 as it opens, following dev-1's health.
    private func sheet() -> Sheet {
        let machines = machines
        let counts = Sheet.Counts()
        let blocker: @MainActor () -> MoveBlocker? = {
            counts.reads += 1
            return SettingsAutomationMachines.blocker(of: machines.machine(named: "dev-1")?.health, for: .claude)
        }
        var facts = AutomationMoveFacts(automation: "Nightly audit", from: "This Mac", to: "dev-1")
        facts.blocker = SettingsAutomationMachines.blocker(of: machines.machine(named: "dev-1")?.health, for: .claude)
        let model = MoveAutomationModel(facts: facts, mover: Mover()) {}
        let follower = AutomationMoveBlockers(model: model, blocker: blocker) { counts.lifted += 1 }
        return Sheet(model: model, follower: follower, counts: counts)
    }

    @Test func reconnectLiftsTheOfflineBlockerAndALostTargetSetsItAgain() async {
        let sheet = sheet()
        let model = sheet.model
        #expect(model.sheet.blocker?.text == "dev-1 is offline since 14:02.")
        #expect(model.sheet.primary?.isEnabled == false)
        health(.online)
        #expect(await eventually { model.facts.blocker == nil })
        #expect(model.sheet.primary?.isEnabled == true)
        #expect(sheet.counts.lifted == 1)
        health(.offline(since: "14:30"))
        #expect(await eventually { model.facts.blocker == .offline(since: "14:30") })
        withExtendedLifetime(sheet) {}
    }

    @Test func signInAgainLiftsTheExpiredSignIn() async {
        health(.failed(.signInExpired([.claude])))
        let sheet = sheet()
        #expect(sheet.model.sheet.blocker?.link == "Sign in again…")
        health(.online)
        #expect(await eventually { sheet.model.facts.blocker == nil })
        withExtendedLifetime(sheet) {}
    }

    @Test func noRoomStaysUntilAnotherBlockerTakesItsPlace() async {
        health(.online)
        let sheet = sheet()
        let model = sheet.model
        var facts = model.facts
        facts.blocker = .noSpace(free: "1 GB", needed: "2 GB")
        model.update(facts)
        // The look at the room set it: the follower read the machines again and kept it.
        #expect(await eventually { sheet.counts.reads == 2 })
        health(.attention(.lowDisk))
        #expect(await eventually { sheet.counts.reads == 3 })
        #expect(model.facts.blocker == .noSpace(free: "1 GB", needed: "2 GB"))
        #expect(sheet.counts.lifted == 0)
        health(.offline(since: "15:00"))
        #expect(await eventually { model.facts.blocker == .offline(since: "15:00") })
        withExtendedLifetime(sheet) {}
    }

    @Test func aMoveUnderWayNoLongerTakesABlocker() async {
        health(.online)
        let sheet = sheet()
        let model = sheet.model
        model.press(.confirm)
        #expect(model.stage == .moving)
        // The stage it reads changed: it read the machines once more.
        #expect(await eventually { sheet.counts.reads == 2 })
        health(.offline(since: "16:00"))
        #expect(await eventually { sheet.counts.reads == 3 })
        #expect(model.facts.blocker == nil)
        withExtendedLifetime(sheet) {}
    }
}
