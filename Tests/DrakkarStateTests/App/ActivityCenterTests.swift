import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Activity center", .hangGuard)
struct ActivityCenterTests {
    private let center = ActivityCenter(threshold: .zero)

    private func begin(
        _ title: String,
        on machine: ActivityMachine = .thisMac,
        by starter: ActivityStarter = .user,
        cancel: ActivityCancel? = nil,
        isShownElsewhere: Bool = false
    ) -> ActivityHandle {
        center.begin(
            title,
            on: machine,
            by: starter,
            afterQuit: .startsOver,
            cancel: cancel,
            isShownElsewhere: isShownElsewhere
        )
    }

    @Test("The user's own activity leads an automatic one; among equals the earliest leads")
    func mainActivity() {
        _ = begin("Syncing docs/ to HardBox", by: .automatic)
        #expect(center.main?.title == "Syncing docs/ to HardBox")
        let add = begin("Adding drakkar to HardBox")
        _ = begin("Moving ws-3 to dev-1")
        #expect(center.main?.title == "Adding drakkar to HardBox")
        add.end()
        #expect(center.main?.title == "Moving ws-3 to dev-1")
        #expect(center.shown.count == 2)
    }

    @Test("An activity shows only once it ran past the threshold; one that ends sooner never shows")
    func threshold() async {
        let gate = Latch()
        let center = ActivityCenter(threshold: .seconds(1)) { _ in await gate.wait() }
        let quick = center.begin("Sending .env to dev-1", on: .server("dev-1"), by: .user, afterQuit: .startsOver)
        let long = center.begin("Adding drakkar to HardBox", on: .server("HardBox"), by: .user, afterQuit: .startsOver)
        #expect(center.shown.isEmpty && center.running.isEmpty && center.main == nil)
        quick.end()
        gate.open()
        #expect(await eventually { !center.shown.isEmpty })
        #expect(center.shown.map(\.title) == ["Adding drakkar to HardBox"])
        long.end()
        #expect(center.activities.isEmpty)
    }

    @Test("One its own window shows stays out of the corner, but quitting would still stop it")
    func shownElsewhere() {
        let push = begin("Pushing main", isShownElsewhere: true)
        #expect(center.shown.isEmpty && center.running.map(\.title) == ["Pushing main"])
        push.update { $0.isShownElsewhere = false }
        #expect(center.shown.map(\.title) == ["Pushing main"])
    }

    @Test("One quitting loses nothing by shows in the corner but is not among what quitting would stop")
    func quitLosesNothing() {
        _ = center.begin(
            "Downloading Drakkar 0.3.3",
            on: .thisMac,
            by: .automatic,
            afterQuit: .startsOver,
            asksBeforeQuit: false
        )
        let add = begin("Adding drakkar to HardBox")
        #expect(center.shown.count == 2)
        #expect(center.running.map(\.title) == ["Adding drakkar to HardBox"])
        add.end()
        #expect(center.running.isEmpty)
    }

    @Test("Cancel stops the activity, takes it out at once and gives the reply; one without Cancel stays")
    func cancel() {
        var stopped = 0
        let add = begin(
            "Adding drakkar to HardBox",
            cancel: ActivityCancel(title: "Add to HardBox cancelled", detail: "Nothing was left on HardBox.") {
                stopped += 1
            }
        )
        let sync = begin("Syncing docs/ to HardBox", by: .automatic)
        let reply = center.cancel(add.id)
        #expect(stopped == 1)
        #expect(reply?.title == "Add to HardBox cancelled" && reply?.detail == "Nothing was left on HardBox.")
        #expect(center.activities.map(\.title) == ["Syncing docs/ to HardBox"])
        #expect(center.cancel(sync.id) == nil && center.cancel(add.id) == nil)
        #expect(center.activities.count == 1 && stopped == 1)
        // The source ends its activity on its own way out too: nothing left to end.
        add.end()
        #expect(center.activities.count == 1)
    }

    @Test("The corner's list groups by machine, This Mac first, then the servers by name")
    func byMachine() {
        _ = begin("Updating Drakkar on dev-1", on: .server("dev-1"), by: .automatic)
        _ = begin("Adding drakkar to HardBox", on: .server("HardBox"))
        _ = begin("Erasing ws-3")
        _ = begin("Syncing docs/ to HardBox", on: .server("HardBox"), by: .automatic)
        let groups = center.byMachine.map { ($0.machine.name, $0.activities.map(\.title)) }
        #expect(groups.map(\.0) == ["This Mac", "dev-1", "HardBox"])
        #expect(groups[2].1 == ["Adding drakkar to HardBox", "Syncing docs/ to HardBox"])
    }

    @Test("A share shows as a percentage, steps as N of M, and both in the tooltip's line")
    func progressWords() {
        let add = begin("Adding drakkar to HardBox")
        add.update { $0.progress = .share(0.42) }
        #expect(center.main?.summary == "Adding drakkar to HardBox · 42%")
        add.update { $0.progress = .steps(2, of: 3) }
        #expect(center.main?.summary == "Adding drakkar to HardBox · 2 of 3")
        #expect(ActivityProgress.steps(2, of: 3).fraction == 2.0 / 3.0)
        add.update { $0.progress = nil }
        #expect(center.main?.summary == "Adding drakkar to HardBox")
    }
}
