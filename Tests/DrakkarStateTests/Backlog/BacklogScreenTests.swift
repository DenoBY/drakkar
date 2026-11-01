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
        #expect(counts.anyLabel == 3)
        #expect(counts.anyProject == 2)
    }

    @Test("All and Any count every task their own filter would show, the text left out")
    func allAndAnyLeaveTheirFilterOut() {
        let screen = BacklogScreen()
        screen.status = .done
        screen.label = .bug
        screen.query = "kitten"
        let counts = screen.counts(Self.tasks, projects: ["api", "web"])
        #expect(counts.anyLabel == 1)
        #expect(counts.all == 3)
        #expect(counts.anyProject == 0)
        screen.status = nil
        screen.label = nil
        screen.project = "api"
        let byProject = screen.counts(Self.tasks, projects: ["api", "web"])
        #expect(byProject.anyProject == Self.tasks.count)
        #expect(byProject.all == 2)
        #expect(byProject.anyLabel == 2)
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

    @Test("A deleted task leaves no opened task or edit behind")
    func forgetsMissingTasks() {
        let screen = BacklogScreen()
        screen.selected = 26
        screen.opened = 26
        screen.editing = 26
        screen.forget(missingFrom: Self.tasks.filter { $0.number != 26 })
        #expect(screen.opened == nil && screen.editing == nil)
    }

    @Test("With nothing selected, the first row shown is")
    func selectsFirstRow() {
        let screen = BacklogScreen()
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 31)
    }

    @Test("A filter that hides the selected task selects the first it shows; clearing it keeps that one")
    func filterMovesSelection() {
        let screen = BacklogScreen()
        screen.selected = 31
        screen.label = .bug
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 31)
        screen.query = "flickers"
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 26)
        screen.clearFilters()
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 26)
    }

    @Test("Deleting the selected task selects the row below, the last one the row above")
    func deleteSelectsNeighbour() {
        let screen = BacklogScreen()
        screen.selected = 30
        #expect(screen.selection(afterDeleting: 30, in: Self.tasks) == 26)
        screen.selected = 18
        #expect(screen.selection(afterDeleting: 18, in: Self.tasks) == 26)
        #expect(screen.selection(afterDeleting: 31, in: Self.tasks) == 18)
    }

    @Test("Nothing shown selects nothing until the task comes back; only folded Done shown selects its top row")
    func emptyAndFolded() {
        let screen = BacklogScreen()
        screen.selected = 26
        screen.query = "nothing like it"
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == nil)
        screen.query = ""
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 26)
        let done = { (number: Int, minutes: Double) in
            BacklogTask(
                number: number,
                title: "Task \(number)",
                status: .done,
                createdAt: Self.now,
                doneAt: Self.now.addingTimeInterval(minutes * 60)
            )
        }
        screen.query = ""
        screen.keepSelection(in: [done(1, 5), done(2, 30)])
        #expect(screen.selected == 2)
    }

    @Test("The task being edited or over the whole area stays selected when a filter hides it")
    func editAndOpenedHoldSelection() {
        let screen = BacklogScreen()
        screen.selected = 31
        screen.editing = 31
        screen.status = .done
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 31)
        screen.editing = nil
        screen.opened = 31
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 31)
        screen.opened = nil
        screen.keepSelection(in: Self.tasks)
        #expect(screen.selected == 5)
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
