import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

/// The Backlog mode's filters, groups and selection, on made-up tasks.
@MainActor
@Suite("Backlog screen")
struct BacklogScreenTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static let tasks = [
        BacklogTask(number: 31, title: "Git log keeps the old branch", label: .bug, projects: ["api"], createdAt: now),
        BacklogTask(number: 30, title: "Show the Todo count", label: .idea, projects: ["web"], createdAt: now),
        BacklogTask(number: 26, title: "Status bar flickers", label: .bug, createdAt: now),
        BacklogTask(
            number: 18,
            title: "Fix reattach",
            label: .bug,
            projects: ["api"],
            status: .inProgress,
            createdAt: now
        ),
        BacklogTask(number: 5, title: "Port the session kitten", label: .feature, status: .done, createdAt: now),
    ]

    @Test("Each filter counts with the others on, never with itself")
    func countsWithTheOtherFilters() {
        let screen = BacklogScreen()
        screen.label = .bug
        screen.status = .todo
        let counts = screen.counts(Self.tasks, projects: ["api", "web"])
        #expect(counts.all == 3)
        #expect(counts.byStatus == [.todo: 2, .inProgress: 1, .done: 0])
        #expect(counts.byLabel == [.bug: 2, .feature: 0, .idea: 1, .chore: 0])
        #expect(counts.byProject == ["api": 1, "web": 0])
    }

    @Test("Filter finds #26 and 26 by number, other text in titles")
    func findsByNumberOrTitle() {
        let screen = BacklogScreen()
        screen.query = "#26"
        #expect(screen.visible(Self.tasks).map(\.number) == [26])
        screen.query = "26"
        #expect(screen.visible(Self.tasks).map(\.number) == [26])
        screen.query = "kitten"
        #expect(screen.visible(Self.tasks).map(\.number) == [5])
        screen.query = "3"
        #expect(screen.visible(Self.tasks).isEmpty)
    }

    @Test("Done starts folded under All and opens when the Done filter is picked")
    func doneFolds() {
        let screen = BacklogScreen()
        let groups = screen.groups(Self.tasks)
        #expect(groups.map(\.status) == [.todo, .inProgress, .done])
        #expect(groups.map(\.isFolded) == [false, false, true])
        screen.status = .done
        #expect(screen.groups(Self.tasks).map(\.isFolded) == [false])
        screen.toggleFold(.done)
        #expect(screen.folded == [.done])
    }

    @Test("Done shows the last done first; the other groups keep the backlog's order")
    func doneByTime() {
        let done = { (number: Int, minutes: Double?) in
            BacklogTask(
                number: number,
                title: "Task \(number)",
                status: .done,
                createdAt: Self.now,
                doneAt: minutes.map { Self.now.addingTimeInterval($0 * 60) }
            )
        }
        let tasks = Self.tasks + [done(4, 5), done(3, 30), done(2, nil), done(1, 30)]
        let groups = BacklogScreen().groups(tasks)
        #expect(groups.map { $0.tasks.map(\.number) } == [[31, 30, 26], [18], [3, 1, 4, 5, 2]])
    }

    @Test("The arrows walk the rows shown, past folded groups, and stop at the ends")
    func arrowsWalkShownRows() {
        let screen = BacklogScreen()
        #expect(screen.task(after: 1, in: Self.tasks) == 31)
        screen.selected = 26
        #expect(screen.task(after: 1, in: Self.tasks) == 18)
        screen.selected = 18
        #expect(screen.task(after: 1, in: Self.tasks) == nil)
        #expect(screen.task(after: -1, in: Self.tasks) == 26)
    }

    @Test("A deleted task leaves no selection, opened task or edit behind")
    func forgetsMissingTasks() {
        let screen = BacklogScreen()
        screen.selected = 26
        screen.opened = 26
        screen.editing = 26
        screen.forget(missingFrom: Self.tasks.filter { $0.number != 26 })
        #expect(screen.selected == nil && screen.opened == nil && screen.editing == nil)
    }

    @Test("Times read as the list and the card say them")
    func dates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let now = Self.now
        #expect(BacklogDates.when(now - 30, now: now, calendar: calendar) == "now")
        #expect(BacklogDates.when(now - 12 * 60, now: now, calendar: calendar) == "12 min")
        #expect(BacklogDates.ago(now - 12 * 60, now: now, calendar: calendar) == "12 min ago")
        #expect(BacklogDates.ago(now - 86_400, now: now, calendar: calendar) == "yesterday")
    }
}
