import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The cards of a report's problems")
struct InboxProblemCardTests {
    private final class Actions: InboxCardActions {
        var started: [Int] = []
        func archive(_ item: InboxItem) {}
        func restore(_ item: InboxItem) {}
        func openTerminal(of item: InboxItem) {}
        func answer(_ item: InboxItem, label: String) {}
        func notATask(_ item: InboxItem) {}
        func runAgain(_ item: InboxItem) {}
        func openWorkspace(of item: InboxItem) {}
        func openWorkspace(of item: InboxItem, point: Int) {}
        func add(_ item: InboxItem, point: Int, from button: NSView) {}
        func start(_ item: InboxItem, point: Int, from button: NSView) { started.append(point) }
        func undoAdd(_ item: InboxItem, point: Int) {}
        func showTools(of item: InboxItem) {}
        func canTurnOn(_ reason: InboxReasonRow) -> Bool { false }
        func showAllow(of block: InboxResumeBlock) {}
        func openSetup(atPath path: String) {}
        func openConnections() {}
        func opens(_ target: MarkdownLinkTarget) {}
        func cancelled() {}
    }

    private static let width: CGFloat = 800
    private static let urgent = InboxPlanPoint(
        title: "MySQL is open",
        detail: "All of it.",
        group: "Prod",
        severity: .urgent,
        state: "happening now",
        tag: "server",
        summary: "Open to the **internet**.",
        solution: "Close the port."
    )

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    private static func item(_ plan: [InboxPlanPoint], project: String? = "/projects/billing", body: String = "")
        -> InboxItem
    {
        InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Logs",
            projectPath: project,
            createdAt: Date(timeIntervalSince1970: 0),
            title: "Report",
            body: body,
            kind: .report(plan: plan, startedTasks: [])
        )
    }

    private static func content(
        _ item: InboxItem,
        taking: Set<Int> = [],
        refusals: [Int: String] = [:]
    ) -> InboxCardContent {
        InboxCardContent(
            item: item,
            look: .started(.done),
            project: "billing",
            pendingAnswer: nil,
            isRerunning: false,
            isRunning: false,
            block: nil,
            hasSession: false,
            sentBy: nil,
            hasProjects: true,
            pointsBeingTaken: taking,
            refusals: refusals
        )
    }

    private static func laidOut(_ card: InboxCardView) {
        card.setFrameSize(NSSize(width: width, height: card.contentHeight(width: width)))
        card.layoutSubtreeIfNeeded()
        subtree(card).forEach { $0.layoutSubtreeIfNeeded() }
    }

    private static func card(_ content: InboxCardContent, actions: Actions) -> InboxCardView {
        let card = InboxCardView(actions: actions)
        card.show(content)
        laidOut(card)
        return card
    }

    private static func problems(in card: NSView) -> [InboxProblemCard] {
        subtree(card).compactMap { $0 as? InboxProblemCard }
    }

    private static func buttons(in view: NSView) -> [ChromeButton] {
        subtree(view).compactMap { $0 as? ChromeButton }.filter { $0.superview != nil }
    }

    private static func button(_ title: String, in view: NSView) -> ChromeButton? {
        buttons(in: view).first { $0.title == title }
    }

    private static func labels(in view: NSView) -> [TextLabel] {
        subtree(view).compactMap { $0 as? TextLabel }
    }

    private static func label(_ text: String, in view: NSView) -> TextLabel? {
        labels(in: view).first { $0.stringValue == text }
    }

    private static func pages(in view: NSView) -> Int {
        subtree(view).count { $0 is MarkdownPreviewView }
    }

    private static func y(of view: NSView, in card: NSView) -> CGFloat {
        view.convert(view.bounds, to: card).minY
    }

    private static func x(of view: NSView, in card: NSView) -> CGFloat {
        view.convert(view.bounds, to: card).minX
    }

    @Test("A point of only title and detail stays the row of the plan, with its buttons in their order and no counts")
    func plainPointStays() {
        let actions = Actions()
        let plan = [InboxPlanPoint(title: "Fix the 500", detail: "On export")]
        let card = Self.card(Self.content(Self.item(plan)), actions: actions)
        #expect(Self.problems(in: card).isEmpty)
        #expect(Self.subtree(card).contains { $0 is InboxPlanRow })
        #expect(Self.label("PLAN", in: card) != nil)
        #expect(Self.label("On export", in: card) != nil)
        #expect(Self.button("Details", in: card) == nil)
        #expect(
            !Self.labels(in: card).contains { $0.stringValue.hasPrefix("Urgent") || $0.stringValue.hasPrefix("Normal") }
        )
        let add = Self.button("Add to Backlog", in: card)
        let start = Self.button("Start agent", in: card)
        #expect(Self.x(of: add ?? card, in: card) < Self.x(of: start ?? card, in: card))
    }

    @Test("Counts, groups in the report's order, urgent first, the plain points after the cards")
    func order() throws {
        let actions = Actions()
        let plan = [
            InboxPlanPoint(title: "plain", detail: "Step"),
            InboxPlanPoint(title: "normal", group: "Prod", severity: .normal),
            Self.urgent,
            InboxPlanPoint(title: "landing", group: "Landing", severity: .normal),
            InboxPlanPoint(title: "no group", summary: "Text"),
        ]
        let card = Self.card(Self.content(Self.item(plan)), actions: actions)
        let counts = try #require(Self.label("Urgent: 1 · Normal: 3", in: card))
        let titles = ["no group", "PROD", "MySQL is open", "normal", "LANDING", "landing", "PLAN", "plain"]
        var last = Self.y(of: counts, in: card)
        for title in titles {
            let label = try #require(Self.label(title, in: card), "\(title)")
            let y = Self.y(of: label, in: card)
            #expect(y > last, "\(title)")
            last = y
        }
    }

    @Test("A count of none is left out")
    func zeroCount() {
        #expect(InboxFormat.counts(.init(urgent: 0, normal: 8)).string == "Normal: 8")
        #expect(InboxFormat.counts(.init(urgent: 2, normal: 0)).string == "Urgent: 2")
        #expect(InboxFormat.counts(.init(urgent: 2, normal: 8)).string == "Urgent: 2 · Normal: 8")
    }

    @Test("Urgent has its colour and its dot; a normal one neither; Start agent comes first, Details last")
    func look() throws {
        let actions = Actions()
        let plan = [Self.urgent, InboxPlanPoint(title: "calm", detail: "More", group: "Prod", summary: "Text")]
        let card = Self.card(Self.content(Self.item(plan)), actions: actions)
        let cards = Self.problems(in: card)
        #expect(cards.count == 2)
        let first = try #require(cards.first)
        #expect(Self.label("MySQL is open", in: first)?.color == Theme.Color.statusError)
        #expect(Self.subtree(first).contains { $0 is StatusDotView })
        #expect(Self.label("calm", in: cards[1])?.color == Theme.Color.textPrimary)
        #expect(!Self.subtree(cards[1]).contains { $0 is StatusDotView })
        #expect(Self.label("happening now", in: first) != nil)
        #expect(Self.label("server", in: first) != nil)
        let texts = Self.subtree(first).compactMap { $0 as? SelectableText }.map(\.text)
        #expect(texts == ["Open to the internet.", "Solution: Close the port."])
        let start = try #require(Self.button("Start agent", in: first))
        let add = try #require(Self.button("Add to Backlog", in: first))
        let details = try #require(Self.button("Details", in: first))
        #expect(Self.x(of: start, in: first) < Self.x(of: add, in: first))
        #expect(Self.x(of: add, in: first) < Self.x(of: details, in: first))
        #expect(start.style == .secondary && add.style == .secondary && details.style == .plain)
    }

    @Test("Details stands at the card's right edge, on the line of the actions, taken or not")
    func detailsAtTheEdge() throws {
        var agent = Self.urgent
        agent.taken = .init(project: "billing", workspace: "fix-it", workspacePath: "/ws", projectPath: "/p")
        var backlog = Self.urgent
        backlog.taken = .init(project: "billing", backlogTask: 3, projectPath: "/p")
        let card = Self.card(Self.content(Self.item([Self.urgent, agent, backlog])), actions: Actions())
        let cards = Self.problems(in: card)
        #expect(cards.count == 3)
        var edges: [CGFloat] = []
        for (index, problem) in cards.enumerated() {
            let details = try #require(Self.button("Details", in: problem))
            edges.append(details.frame.maxX)
            let edge: CGFloat = problem.bounds.width - InboxMetrics.problemSide + DesignTokens.Space.s12
            #expect(details.frame.maxX == edge)
            let left: NSView = try #require(
                index == 0
                    ? Self.button("Add to Backlog", in: problem)
                    : Self.subtree(problem).first { $0 is InboxTakenLine }
            )
            #expect(details.frame.minY == left.frame.minY, "on the same line")
            #expect(left.frame.maxX < details.frame.minX, "clear of what stands left of it")
        }
        #expect(Set(edges).count == 1)
    }

    @Test("A long title and state wrap and stay inside the card, and the card grows for them")
    func longHead() throws {
        let actions = Actions()
        let plan = [
            InboxPlanPoint(
                title: String(repeating: "A very long title of a problem ", count: 8),
                severity: .urgent,
                state: String(repeating: "a very long state ", count: 12),
                tag: "export"
            )
        ]
        let card = Self.card(Self.content(Self.item(plan)), actions: actions)
        let problem = try #require(Self.problems(in: card).first)
        problem.layoutSubtreeIfNeeded()
        for view in Self.labels(in: problem) {
            #expect(view.frame.maxX <= problem.bounds.maxX - InboxMetrics.problemSide + 1)
            #expect(view.frame.maxY <= problem.bounds.maxY)
        }
        let start = try #require(Self.button("Start agent", in: problem))
        let chip = try #require(Self.label("export", in: problem)?.superview)
        #expect(chip.frame.maxY <= start.frame.minY)
        #expect(start.frame.maxY <= problem.bounds.maxY)
    }

    @Test("Without detail no Details; a report holds a page only for its body and each open Details")
    func pagesOnlyWhenOpen() throws {
        let actions = Actions()
        let plan = [Self.urgent, InboxPlanPoint(title: "no detail", group: "Prod", summary: "Text")]
        let card = Self.card(Self.content(Self.item(plan, body: "Overall.")), actions: actions)
        #expect(Self.pages(in: card) == 1)
        let cards = Self.problems(in: card)
        #expect(Self.button("Details", in: cards[1]) == nil)

        let details = try #require(Self.button("Details", in: cards[0]))
        let start = try #require(Self.button("Start agent", in: cards[0]))
        let frame = start.frame
        details.onPress?()
        Self.laidOut(card)
        #expect(Self.pages(in: card) == 2)
        #expect(details.icon == .chevronDown)
        #expect(start.frame == frame, "the buttons stay where they were")

        details.onPress?()
        Self.laidOut(card)
        #expect(Self.pages(in: card) == 1)
        #expect(details.icon == .chevronRight)
    }

    @Test("Details stays open as the card builds again, and closes on another item")
    func openDetailsLast() throws {
        let actions = Actions()
        let item = Self.item([Self.urgent])
        let card = Self.card(Self.content(item), actions: actions)
        let details = try #require(Self.button("Details", in: card))
        details.onPress?()
        Self.laidOut(card)
        #expect(Self.pages(in: card) == 1)

        var taken = item
        taken.kind = .report(
            plan: [
                {
                    var point = Self.urgent
                    point.taken = .init(
                        project: "billing",
                        workspace: "fix-it",
                        workspacePath: "/ws",
                        projectPath: "/p"
                    )
                    return point
                }()
            ],
            startedTasks: []
        )
        card.show(Self.content(taken))
        Self.laidOut(card)
        #expect(Self.pages(in: card) == 1)
        #expect(Self.button("Details", in: card)?.icon == .chevronDown)

        card.show(Self.content(Self.item([Self.urgent])))
        Self.laidOut(card)
        #expect(Self.pages(in: card) == 0)
    }

    @Test("A taken problem loses its colour, dot and text, keeps Details and says where it went")
    func taken() throws {
        let actions = Actions()
        var agent = Self.urgent
        agent.taken = .init(project: "billing", workspace: "fix-it", workspacePath: "/ws", projectPath: "/p")
        var backlog = Self.urgent
        backlog.title = "In the backlog"
        backlog.taken = .init(project: "billing", backlogTask: 3, projectPath: "/p")
        let card = Self.card(Self.content(Self.item([agent, backlog])), actions: actions)
        let cards = Self.problems(in: card)
        let first = cards[0]
        #expect(Self.label("MySQL is open", in: first)?.color == Theme.Color.textBody)
        #expect(
            !Self.subtree(first).compactMap { $0 as? StatusDotView }.contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.style == .error
            }
        )
        #expect(Self.subtree(first).compactMap { $0 as? SelectableText }.isEmpty)
        #expect(Self.label("Working in fix-it", in: first) != nil)
        #expect(Self.button("Go to workspace", in: first) != nil)
        #expect(Self.button("Details", in: first) != nil)
        #expect(Self.button("Start agent", in: first) == nil)
        #expect(Self.label("happening now", in: first) != nil)
        #expect(Self.label("In billing backlog", in: cards[1]) != nil)
        #expect(Self.button("Undo", in: cards[1]) != nil)
    }

    @Test("A report without a project opens a menu from both buttons")
    func noProject() throws {
        let actions = Actions()
        let card = Self.card(Self.content(Self.item([Self.urgent], project: nil)), actions: actions)
        #expect(Self.button("Start agent", in: card)?.trailingIcon == .chevronDown)
        #expect(Self.button("Add to Backlog", in: card)?.trailingIcon == .chevronDown)
        Self.button("Start agent", in: card)?.onPress?()
        #expect(actions.started == [0])
    }

    @Test("While a point is being taken only its own buttons are off, on a card and on a row")
    func buttonsOff() throws {
        let actions = Actions()
        let plan = [
            Self.urgent, InboxPlanPoint(title: "calm", group: "Prod", summary: "Text"),
            InboxPlanPoint(title: "plain", detail: "Step"),
            InboxPlanPoint(title: "other", detail: "Step"),
        ]
        let card = Self.card(Self.content(Self.item(plan), taking: [0, 2]), actions: actions)
        let cards = Self.problems(in: card)
        #expect(Self.button("Start agent", in: cards[0])?.isEnabled == false)
        #expect(Self.button("Add to Backlog", in: cards[0])?.isEnabled == false)
        #expect(Self.button("Details", in: cards[0])?.isEnabled == true)
        #expect(Self.button("Start agent", in: cards[1])?.isEnabled == true)
        let rows = Self.subtree(card).compactMap { $0 as? InboxPlanRow }
        #expect(rows[0].startButton.isEnabled == false)
        #expect(rows[0].addButton.isEnabled == false)
        #expect(rows[1].startButton.isEnabled == true)
    }

    @Test("A refusal stands at its point: under a card's buttons and in a row, with no box at the card's end")
    func refusalAtThePoint() throws {
        let actions = Actions()
        let reason = "The name is taken."
        let plan = [
            Self.urgent, InboxPlanPoint(title: "calm", group: "Prod", summary: "Text"),
            InboxPlanPoint(title: "plain", detail: "Step"),
        ]
        let card = Self.card(Self.content(Self.item(plan), refusals: [0: reason, 2: reason]), actions: actions)
        let cards = Self.problems(in: card)
        let line = try #require(Self.label(reason, in: cards[0])?.superview)
        let start = try #require(Self.button("Start agent", in: cards[0]))
        #expect(line.frame.minY >= start.frame.maxY)
        #expect(line.frame.maxY <= cards[0].bounds.maxY)
        #expect(Self.label(reason, in: cards[1]) == nil)

        let row = try #require(Self.subtree(card).compactMap { $0 as? InboxPlanRow }.first)
        row.layoutSubtreeIfNeeded()
        let inRow = try #require(Self.label(reason, in: row)?.superview)
        #expect(inRow.frame.maxY <= row.bounds.maxY)
        #expect(!inRow.frame.intersects(try #require(Self.label("Step", in: row)).frame))
    }
}
