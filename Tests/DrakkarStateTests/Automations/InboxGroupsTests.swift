import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("The groups of the Inbox's list")
struct InboxGroupsTests {
    private static let question = InboxItem.Kind.question(options: [], answer: nil)

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private var now: Date { at(2026, 12, 29, 14, 0) }

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
            ?? .distantPast
    }

    private func item(_ title: String, _ date: Date, _ kind: InboxItem.Kind = .digest) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Log check",
            createdAt: date,
            title: title,
            kind: kind
        )
    }

    private func needsAnswer(_ item: InboxItem) -> Bool {
        item.kind == Self.question
    }

    private func ordered(_ items: [InboxItem]) -> [InboxItem] {
        InboxGroup.inOrder(items, needsAnswer: { needsAnswer($0) }, calendar: calendar)
    }

    private func read(_ items: [InboxItem], now: Date? = nil) -> [String] {
        InboxGroup.groups(of: items, needsAnswer: { needsAnswer($0) }, now: now ?? self.now, calendar: calendar)
            .flatMap { [$0.heading?.title ?? ""] + $0.items.map(\.title) }
    }

    @Test("Questions come first whatever their day, then the days with the newest first")
    func questionsThenDays() {
        let items = [
            item("Links", at(2026, 12, 29, 13, 9)),
            item("Update?", at(2026, 12, 29, 8, 30), Self.question),
            item("Backup", at(2026, 12, 29, 3, 0)),
            item("Late", at(2026, 12, 28, 23, 59)),
            item("Old?", at(2026, 12, 26, 18, 0), Self.question),
            item("Logs", at(2026, 12, 24, 18, 0)),
        ]
        #expect(
            read(ordered(items)) == [
                "NEEDS AN ANSWER", "Update?", "Old?", "TODAY", "Links", "Backup", "YESTERDAY", "Late", "DEC 24",
                "Logs",
            ]
        )
    }

    @Test("A heading without items is left out, as a filter leaves it")
    func emptyGroups() {
        #expect(read([]).isEmpty)
        #expect(read([item("Logs", at(2026, 12, 24, 18, 0))]) == ["DEC 24", "Logs"])
    }

    @Test("The same day of two years is two groups")
    func anotherYear() {
        let items = [item("New", at(2026, 12, 24, 9, 0)), item("Old", at(2025, 12, 24, 9, 0))]
        #expect(read(ordered(items)) == ["DEC 24", "New", "DEC 24, 2025", "Old"])
    }

    @Test("Past midnight today's items are yesterday's")
    func midnight() {
        let items = [item("Links", at(2026, 12, 29, 13, 9))]
        #expect(read(items) == ["TODAY", "Links"])
        #expect(read(items, now: at(2026, 12, 30, 0, 1)) == ["YESTERDAY", "Links"])
    }

    @Test("An item a server's clock puts among those of another day goes to its own day, each day once")
    func serverClock() {
        let items = [
            item("Mac", at(2026, 12, 28, 23, 58)), item("Server", at(2026, 12, 29, 0, 5)),
            item("Ahead", at(2026, 12, 30, 1, 0)),
        ]
        #expect(read(ordered(items)) == ["TODAY", "Ahead", "Server", "YESTERDAY", "Mac"])
    }
}

@Suite("The order of the Inbox's list", .serialized)
@MainActor
struct InboxOrderTests {
    private struct Listed {
        let fixture: AutomationsFixture
        let report: InboxItem
        let question: InboxItem
        let billing: InboxItem
    }

    private static let root = "/projects/billing"

    private func listed() async throws -> Listed {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let now = Date()
        let plain = InboxItem.Kind.report(plan: [], startedTasks: [])
        let list = Listed(
            fixture: fixture,
            report: try fixture.item(plain, title: "Report", createdAt: now),
            question: try fixture.item(
                .question(options: [InboxOption(label: "billing", outcome: "Creates a task")], answer: nil),
                title: "Question",
                createdAt: now - 60
            ),
            billing: try fixture.item(plain, title: "Billing", projectPath: Self.root, createdAt: now - 120)
        )
        await fixture.inbox.reload()
        fixture.inbox.screenOpened()
        return list
    }

    private func headings(_ inbox: InboxStore) -> [String] {
        inbox.groups(of: inbox.visibleItems, now: Date()).map { $0.heading?.title ?? "" }
    }

    @Test("The question is the first row: the open screen selects it, and so do Archive and Delete of others")
    func questionLeads() async throws {
        let list = try await listed()
        let inbox = list.fixture.inbox
        let order = [list.question.id, list.report.id, list.billing.id]
        #expect(inbox.visibleItems.map(\.id) == order)
        #expect(inbox.selectedID == list.question.id)

        inbox.extendSelection(by: 1, in: order)
        #expect(inbox.selection.ids == [list.question.id, list.report.id])
        #expect(inbox.selectedItems.map(\.id) == [list.question.id, list.report.id])

        inbox.select(list.billing.id)
        inbox.archive(list.billing.id)
        #expect(inbox.selectedID == list.question.id)
        inbox.select(list.report.id)
        #expect(inbox.delete(list.report.id) == .deleted)
        #expect(inbox.selectedID == list.question.id)
    }

    @Test("A question answered goes to its day, its answer still on its way to the agent")
    func answeredGoesToItsDay() async throws {
        let list = try await listed()
        let inbox = list.fixture.inbox
        #expect(headings(inbox).first == "NEEDS AN ANSWER")
        inbox.pendingAnswers[list.question.id] = "billing"
        #expect(!headings(inbox).contains("NEEDS AN ANSWER"))
        #expect(inbox.visibleItems.map(\.id) == [list.report.id, list.question.id, list.billing.id])
    }

    @Test("The Project filter drops the group it leaves empty; Archive has one group and no heading")
    func filterAndArchive() async throws {
        let list = try await listed()
        let inbox = list.fixture.inbox
        inbox.setFilter(.project(Self.root))
        #expect(headings(inbox).count == 1)
        #expect(!headings(inbox).contains("NEEDS AN ANSWER"))
        inbox.setFilter(.any)

        inbox.archive([list.report.id, list.question.id])
        inbox.setView(.archive)
        #expect(inbox.visibleItems.map(\.id) == [list.report.id, list.question.id])
        #expect(headings(inbox) == [""])
        inbox.setFilter(.project(Self.root))
        #expect(headings(inbox).isEmpty)
    }
}
