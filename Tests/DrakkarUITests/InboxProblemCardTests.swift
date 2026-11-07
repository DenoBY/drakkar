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
        var placements: [PopupMenu.Placement] = []
        var starters: [NSView] = []
        var wentTo: [Int] = []
        var undone: [Int] = []
        func archive(_ item: InboxItem) {}
        func restore(_ item: InboxItem) {}
        func openTerminal(of item: InboxItem) {}
        func answer(_ item: InboxItem, label: String) {}
        func notATask(_ item: InboxItem) {}
        func runAgain(_ item: InboxItem) {}
        func openWorkspace(of item: InboxItem) {}
        func goToAgent(of item: InboxItem, point: Int) { wentTo.append(point) }
        func add(_ item: InboxItem, point: Int, from button: NSView) {}
        func start(_ item: InboxItem, point: Int, from button: NSView, placement: PopupMenu.Placement) {
            started.append(point)
            placements.append(placement)
            starters.append(button)
        }
        func undoAdd(_ item: InboxItem, point: Int) { undone.append(point) }
        func showTools(of item: InboxItem) {}
        func canTurnOn(_ reason: InboxReasonRow) -> Bool { false }
        func showAllow(of block: InboxResumeBlock) {}
        func openSetup(atPath path: String) {}
        func opens(_ target: MarkdownLinkTarget) {}
        func cancelled() {}
    }

    private static let width: CGFloat = 800
    private static let urgent = InboxPlanPoint(
        title: "MySQL is open",
        detail: "All of it.",
        group: "Prod",
        severity: .urgent,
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
        refusals: [Int: String] = [:],
        hasLivePanes: Bool = true
    ) -> InboxCardContent {
        var links: [Int: InboxPlanPoint.Taken.Link] = [:]
        if case .report(let plan, _) = item.kind {
            for (index, point) in plan.enumerated() {
                links[index] = point.taken?.link(hasLivePane: hasLivePanes)
            }
        }
        return InboxCardContent(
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
            refusals: refusals,
            links: links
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
        #expect(InboxFormat.counts(.init(urgent: 0, high: 0, normal: 8)).string == "Normal: 8")
        #expect(InboxFormat.counts(.init(urgent: 2, high: 0, normal: 0)).string == "Urgent: 2")
        #expect(InboxFormat.counts(.init(urgent: 2, high: 0, normal: 8)).string == "Urgent: 2 · Normal: 8")
        #expect(InboxFormat.counts(.init(urgent: 0, high: 1, normal: 2)).string == "High: 1 · Normal: 2")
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

    @Test("A long title wraps and stays inside the card, and the card grows for it")
    func longHead() throws {
        let actions = Actions()
        let plan = [
            InboxPlanPoint(
                title: String(repeating: "A very long title of a problem ", count: 8),
                severity: .urgent,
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
        #expect(Self.label("server", in: first) != nil)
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

    @Test("With a project only Start agent wears the chevron of a menu, on a card and in a row")
    func withProject() throws {
        let plan = [Self.urgent, InboxPlanPoint(title: "plain", detail: "Step")]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        let problem = try #require(Self.problems(in: card).first)
        let row = try #require(Self.subtree(card).compactMap { $0 as? InboxPlanRow }.first)
        #expect(Self.button("Start agent", in: problem)?.trailingIcon == .chevronDown)
        #expect(Self.button("Add to Backlog", in: problem)?.trailingIcon == nil)
        #expect(row.startButton.trailingIcon == .chevronDown)
        #expect(row.addButton.trailingIcon == nil)
    }

    @Test("The menu of Start agent hangs under the button: from its left on a card, from its right in the plan")
    func startMenuPlacement() throws {
        let actions = Actions()
        let plan = [Self.urgent, InboxPlanPoint(title: "plain", detail: "Step")]
        let card = Self.card(Self.content(Self.item(plan)), actions: actions)
        let problem = try #require(Self.problems(in: card).first)
        let row = try #require(Self.subtree(card).compactMap { $0 as? InboxPlanRow }.first)
        problem.startButton.onPress?()
        row.startButton.onPress?()
        #expect(actions.placements == [.belowLeading, .belowTrailing])
        #expect(actions.starters.first === problem.startButton)
        #expect(actions.starters.last === row.startButton)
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

    // MARK: - Chips of a card

    // The metrics of tokens are Double, and `#expect` compares a CGFloat with a Double as unequal.
    private static let cardSide = CGFloat(InboxMetrics.problemSide)
    private static let rowSide = CGFloat(InboxMetrics.decisionSide)
    private static let firstLineMiddle = CGFloat(InboxMetrics.problemTop) + CGFloat(InboxMetrics.decisionName) / 2

    private static func problem(
        _ point: InboxPlanPoint,
        width: CGFloat,
        link: InboxPlanPoint.Taken.Link? = nil
    ) -> InboxProblemCard {
        let card = InboxProblemCard(
            point: point,
            needsProject: false,
            isBeingTaken: false,
            refusal: nil,
            link: link,
            onEscape: {}
        )
        card.frame = NSRect(x: 0, y: 0, width: width, height: card.height(width: width))
        card.layoutSubtreeIfNeeded()
        return card
    }

    private static func chips(in view: NSView) -> [InboxRepositoryChip] {
        subtree(view).compactMap { $0 as? InboxRepositoryChip }
    }

    private static func problemPoint(title: String, tag: String? = nil, repositories: [String] = []) -> InboxPlanPoint {
        InboxPlanPoint(
            title: title,
            repositories: repositories,
            severity: .normal,
            tag: tag,
            summary: "What is wrong.",
            solution: "What to do."
        )
    }

    private static let longTitle = String(repeating: "A very long title of a problem ", count: 8)

    @Test("Chips stand at the right edge of the first line, 8 apart, a short title at the left")
    func chipsAtTheRight() throws {
        let width: CGFloat = 700
        let card = Self.problem(Self.problemPoint(title: "Short", tag: "code", repositories: ["billing"]), width: width)
        let chips = Self.chips(in: card)
        #expect(chips.count == 2)
        let edge = width - Self.cardSide
        #expect(chips[1].frame.maxX == edge)
        #expect(chips[1].frame.minX - chips[0].frame.maxX == CGFloat(DesignTokens.Space.s8))
        let line = Self.firstLineMiddle
        #expect(chips.allSatisfy { $0.frame.midY == line })
        let title = try #require(Self.label("Short", in: card))
        #expect(title.frame.minX == Self.cardSide)
        #expect(title.frame.maxX < chips[0].frame.minX)
    }

    @Test("A title that doesn't fit wraps before the chips, 12 off them, and they stay on its first line")
    func titleWrapsBeforeChips() throws {
        let width: CGFloat = 700
        let card = Self.problem(Self.problemPoint(title: Self.longTitle, tag: "code"), width: width)
        let chip = try #require(Self.chips(in: card).first)
        let title = try #require(Self.label(Self.longTitle, in: card))
        #expect(title.frame.height > InboxMetrics.decisionName)
        #expect(chip.frame.minX - title.frame.maxX == CGFloat(DesignTokens.Space.s12))
        #expect(chip.frame.maxX == width - Self.cardSide)
        #expect(chip.frame.midY == Self.firstLineMiddle)
    }

    @Test("A title left less than half the line takes the line, the chips go under it and wrap inside the card")
    func chipsGoUnderTitle() throws {
        let width: CGFloat = 300
        let names = ["billing-service", "payments-gateway", "notifications"]
        let card = Self.problem(Self.problemPoint(title: Self.longTitle, repositories: names), width: width)
        let chips = Self.chips(in: card)
        let title = try #require(Self.label(Self.longTitle, in: card))
        #expect(title.frame.width == width - Self.cardSide * 2)
        #expect(chips[0].frame.minX == Self.cardSide)
        let underTitle = chips[0].frame.minY - title.frame.maxY
        #expect(abs(underTitle - CGFloat(DesignTokens.Space.s2)) <= 1, "just under the title")
        #expect(chips.allSatisfy { $0.frame.maxX <= width - Self.cardSide })
        #expect(Set(chips.map(\.frame.minY)).count > 1, "the chips wrap")
        let text = try #require(Self.subtree(card).compactMap { $0 as? SelectableText }.first)
        let lowest = try #require(chips.map(\.frame.maxY).max())
        #expect(abs(text.frame.minY - lowest - CGFloat(DesignTokens.Space.s6)) <= 1, "6 under the chips' last line")
    }

    @Test("A title that fits beside the chips stays beside them, even with less than half the line left")
    func shortTitleKeepsChipsBeside() throws {
        let width: CGFloat = 300
        let names = ["billing-service", "payments"]
        let card = Self.problem(Self.problemPoint(title: "Hi", repositories: names), width: width)
        let chips = Self.chips(in: card)
        let room = width - Self.cardSide * 2 - InboxRepositoryChip.lineWidth(of: chips) - 12
        try #require(room < (width - Self.cardSide * 2) / 2)
        #expect(chips[1].frame.maxX == width - Self.cardSide)
        #expect(chips[0].frame.midY == Self.firstLineMiddle)
    }

    @Test("The dot of an urgent title counts in the room it needs, and the title stays clear of the chips")
    func urgentTitleBesideChips() throws {
        let card = Self.problem(Self.urgent, width: 700)
        let chip = try #require(Self.chips(in: card).first)
        let title = try #require(Self.label("MySQL is open", in: card))
        #expect(title.frame.minX == Self.cardSide + Metrics.dotLarge + CGFloat(DesignTokens.Space.s6))
        #expect(title.frame.maxX < chip.frame.minX)
        #expect(chip.frame.maxX == 700 - Self.cardSide)
    }

    @Test("Title to text is 6, text to Solution stays 2")
    func gapUnderTitle() throws {
        let card = Self.problem(Self.problemPoint(title: "Short", tag: "code"), width: 700)
        let texts = Self.subtree(card).compactMap { $0 as? SelectableText }
        #expect(texts.count == 2)
        let line = CGFloat(InboxMetrics.problemTop) + CGFloat(InboxMetrics.decisionName)
        #expect(texts[0].frame.minY - line == CGFloat(DesignTokens.Space.s6))
        #expect(texts[1].frame.minY - texts[0].frame.maxY == CGFloat(DesignTokens.Space.s2))
    }

    // MARK: - Chips of a plan's point

    private static func row(
        _ point: InboxPlanPoint,
        width: CGFloat,
        link: InboxPlanPoint.Taken.Link? = nil
    ) -> InboxPlanRow {
        let row = InboxPlanRow(point: point, needsProject: false, link: link)
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.height(width: width))
        row.layoutSubtreeIfNeeded()
        return row
    }

    private static func planPoint(
        title: String = "Fix the 500",
        detail: String? = "On export",
        repositories: [String] = ["billing", "shop"]
    ) -> InboxPlanPoint {
        InboxPlanPoint(title: title, detail: detail, repositories: repositories)
    }

    @Test("A point's chips stand just left of its buttons, 12 off them and off the text, 8 apart, on their middle")
    func planChipsBesideButtons() throws {
        let width: CGFloat = 700
        let row = Self.row(Self.planPoint(), width: width)
        let chips = Self.chips(in: row)
        #expect(chips.count == 2)
        let gap = CGFloat(DesignTokens.Space.s12)
        #expect(row.addButton.frame.minX - chips[1].frame.maxX == gap)
        #expect(chips[1].frame.minX - chips[0].frame.maxX == CGFloat(DesignTokens.Space.s8))
        #expect(chips.allSatisfy { $0.frame.midY == row.addButton.frame.midY })
        #expect(row.addButton.frame.midY == row.bounds.midY)
        let title = try #require(Self.label("Fix the 500", in: row))
        let detail = try #require(Self.label("On export", in: row))
        #expect(chips[0].frame.minX - title.frame.maxX == gap)
        #expect(detail.frame.maxX == title.frame.maxX)
        #expect(row.startButton.frame.maxX == width - Self.rowSide)
    }

    @Test("A title's column follows the buttons' real width, with chips or without")
    func planColumnFromButtons() throws {
        let width: CGFloat = 700
        let row = Self.row(Self.planPoint(repositories: []), width: width)
        let title = try #require(Self.label("Fix the 500", in: row))
        #expect(row.addButton.frame.minX - title.frame.maxX == CGFloat(DesignTokens.Space.s12))
        row.addButton.title = "Add it to the Backlog of this project now"
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        #expect(row.addButton.frame.minX - title.frame.maxX == CGFloat(DesignTokens.Space.s12))
    }

    @Test("The title and detail of a plan's point stay 1 apart")
    func planDetailGap() throws {
        let row = Self.row(Self.planPoint(), width: 700)
        let title = try #require(Self.label("Fix the 500", in: row))
        let detail = try #require(Self.label("On export", in: row))
        #expect(detail.frame.minY - title.frame.maxY == CGFloat(InboxMetrics.decisionGap))
    }

    @Test("A long title wraps before a point's chips while it keeps half the column")
    func planTitleWrapsBeforeChips() throws {
        let title = String(repeating: "Retry the payment webhook ", count: 6)
        let row = Self.row(Self.planPoint(title: title, repositories: ["billing"]), width: 700)
        let chip = try #require(Self.chips(in: row).first)
        let label = try #require(Self.label(title, in: row))
        #expect(label.frame.height > InboxMetrics.decisionName)
        #expect(chip.frame.minX - label.frame.maxX == CGFloat(DesignTokens.Space.s12))
        #expect(chip.frame.midY == row.addButton.frame.midY)
    }

    @Test("A text left less than half the column takes it: chips go under it, the buttons stay on the row's middle")
    func planChipsGoUnder() throws {
        let width: CGFloat = 480
        let title = String(repeating: "Retry the payment webhook ", count: 6)
        let names = ["billing-service", "payments-gateway"]
        let row = Self.row(Self.planPoint(title: title, repositories: names), width: width)
        let chips = Self.chips(in: row)
        let detail = try #require(Self.label("On export", in: row))
        let label = try #require(Self.label(title, in: row))
        #expect(chips[0].frame.minX == Self.rowSide)
        #expect(chips[0].frame.minY - detail.frame.maxY == CGFloat(DesignTokens.Space.s2))
        #expect(label.frame.maxX == row.addButton.frame.minX - CGFloat(DesignTokens.Space.s12))
        #expect(chips.allSatisfy { $0.frame.maxX <= label.frame.maxX })
        #expect(row.addButton.frame.midY == row.bounds.midY)
        #expect(chips.allSatisfy { $0.frame.maxY <= row.bounds.maxY })
    }

    @Test("A narrow row keeps its text, chips and buttons inside and apart")
    func planNarrow() throws {
        let width: CGFloat = 360
        let title = String(repeating: "Retry the payment webhook ", count: 3)
        let row = Self.row(Self.planPoint(title: title, repositories: ["billing"]), width: width)
        let label = try #require(Self.label(title, in: row))
        #expect(label.frame.width > 0)
        #expect(row.startButton.frame.maxX <= width - Self.rowSide)
        #expect(label.frame.maxX < row.addButton.frame.minX)
        #expect(row.addButton.frame.minX >= Self.rowSide)
        for chip in Self.chips(in: row) {
            #expect(chip.frame.maxX <= label.frame.maxX)
            #expect(chip.frame.maxY <= row.bounds.maxY)
        }
    }

    @Test("A taken point has no buttons: its chips stand at the row's right edge, on its middle")
    func planTakenChips() throws {
        let width: CGFloat = 700
        var point = Self.planPoint()
        point.taken = .init(project: "billing", workspace: "fix-it", workspacePath: "/ws", projectPath: "/p")
        let row = Self.row(point, width: width, link: .workspace)
        let chips = Self.chips(in: row)
        #expect(Self.button("Add to Backlog", in: row) == nil)
        #expect(chips[1].frame.maxX == width - Self.rowSide)
        #expect(chips.allSatisfy { $0.frame.midY == row.bounds.midY })
        let line = try #require(Self.subtree(row).first { $0 is InboxTakenLine })
        #expect(line.frame.maxX < chips[0].frame.minX)
    }

    // MARK: - What became of a point

    private struct Status {
        var taken: InboxPlanPoint.Taken
        var hasLivePane: Bool
        var words: String
        var link: String?
        var dot: DotStyle?

        var testDescription: String { "\(words), \(link ?? "no link"), live pane \(hasLivePane)" }
    }

    private static let inWorkspace = InboxPlanPoint.Taken(
        project: "billing",
        workspace: "fix-it",
        workspacePath: "/ws",
        projectPath: "/p"
    )

    private static func inMain(branch: String?, status: InboxPlanPoint.Taken.Status = .working) -> InboxPlanPoint.Taken
    {
        .init(project: "billing", projectPath: "/p", mainCheckout: .init(branch: branch), status: status)
    }

    private static func inWorkspace(status: InboxPlanPoint.Taken.Status, isMerged: Bool = false)
        -> InboxPlanPoint.Taken
    {
        var taken = inWorkspace
        taken.status = status
        taken.isMerged = isMerged
        return taken
    }

    private static let statuses: [Status] = [
        .init(
            taken: inWorkspace(status: .working),
            hasLivePane: true,
            words: "Working in fix-it",
            link: "Go to workspace",
            dot: .working
        ),
        .init(
            taken: inWorkspace(status: .needsYou),
            hasLivePane: true,
            words: "Needs you",
            link: "Go to workspace",
            dot: .waiting
        ),
        .init(
            taken: inWorkspace(status: .finished),
            hasLivePane: true,
            words: "Agent finished",
            link: "Go to workspace"
        ),
        .init(
            taken: inWorkspace(status: .finished),
            hasLivePane: false,
            words: "Agent finished",
            link: "Go to session"
        ),
        .init(taken: inWorkspace(status: .working, isMerged: true), hasLivePane: true, words: "Done"),
        .init(taken: inWorkspace(status: .finished, isMerged: true), hasLivePane: false, words: "Done"),
        .init(
            taken: inMain(branch: "develop"),
            hasLivePane: true,
            words: "Working in develop",
            link: "Go to session",
            dot: .working
        ),
        .init(
            taken: inMain(branch: nil),
            hasLivePane: true,
            words: "Working in main checkout",
            link: "Go to session",
            dot: .working
        ),
        .init(
            taken: inMain(branch: "main", status: .needsYou),
            hasLivePane: true,
            words: "Needs you",
            link: "Go to session",
            dot: .waiting
        ),
        .init(
            taken: inMain(branch: "main", status: .finished),
            hasLivePane: false,
            words: "Agent finished",
            link: "Go to session"
        ),
        .init(
            taken: .init(project: "billing", backlogTask: 3, projectPath: "/p"),
            hasLivePane: false,
            words: "In billing backlog",
            link: "Undo"
        ),
    ]

    @Test("The line of a point says what its agent does and links to it, on a card and in a row")
    func statusLines() throws {
        for status in Self.statuses {
            var problem = Self.urgent
            problem.taken = status.taken
            var plain = Self.planPoint()
            plain.taken = status.taken
            let content = Self.content(Self.item([problem, plain]), hasLivePanes: status.hasLivePane)
            let card = Self.card(content, actions: Actions())
            let holders: [NSView] = [
                try #require(Self.problems(in: card).first),
                try #require(Self.subtree(card).first { $0 is InboxPlanRow }),
            ]
            for holder in holders {
                let line = try #require(Self.subtree(holder).compactMap { $0 as? InboxTakenLine }.first)
                let name = status.testDescription
                #expect(Self.labels(in: line).map(\.stringValue).contains(status.words), "\(name)")
                #expect(Self.buttons(in: line).map(\.title) == (status.link.map { [$0] } ?? []), "\(name)")
                let dots = Self.subtree(line).compactMap { $0 as? StatusDotView }
                #expect(dots.map(\.style) == (status.dot.map { [$0] } ?? []), "\(name)")
                #expect(dots.allSatisfy { $0.showsHalo == ($0.style == .working) }, "\(name)")
                let checks = Self.subtree(line).compactMap { $0 as? IconView }
                #expect(checks.map(\.icon) == (status.dot == nil ? [.check] : []), "\(name)")
                #expect(Self.button("Start agent", in: holder) == nil, "\(name)")
            }
        }
    }

    @Test("The link goes to the agent, Undo undoes the backlog, each on its own point")
    func linkActions() throws {
        var agent = Self.planPoint()
        agent.taken = Self.inMain(branch: "main")
        var backlog = Self.planPoint(title: "other")
        backlog.taken = .init(project: "billing", backlogTask: 3, projectPath: "/p")
        var card = Self.urgent
        card.taken = Self.inWorkspace
        let actions = Actions()
        let view = Self.card(Self.content(Self.item([agent, backlog, card])), actions: actions)
        try #require(Self.button("Go to session", in: view)).onPress?()
        try #require(Self.button("Go to workspace", in: view)).onPress?()
        try #require(Self.button("Undo", in: view)).onPress?()
        #expect(actions.wentTo == [0, 2])
        #expect(actions.undone == [1])
    }

    @Test("A pane closing changes the link with the point the same")
    func linkFollowsThePane() throws {
        var point = Self.planPoint()
        point.taken = Self.inWorkspace(status: .finished)
        let item = Self.item([point])
        let card = Self.card(Self.content(item, hasLivePanes: true), actions: Actions())
        #expect(Self.button("Go to workspace", in: card) != nil)
        card.show(Self.content(item, hasLivePanes: false))
        Self.laidOut(card)
        #expect(Self.button("Go to workspace", in: card) == nil)
        #expect(Self.button("Go to session", in: card) != nil)
    }

    @Test("A long workspace name gives way to the link, which stays whole and in the line")
    func longNameKeepsLink() throws {
        let name = String(repeating: "l2-skaner-uazvimostej-atakoval-lendi", count: 4)
        var point = Self.planPoint(repositories: [])
        point.taken = .init(project: "billing", workspace: name, workspacePath: "/ws", projectPath: "/p")
        let row = Self.row(point, width: 400, link: .workspace)
        let line = try #require(Self.subtree(row).compactMap { $0 as? InboxTakenLine }.first)
        line.layoutSubtreeIfNeeded()
        let link = try #require(Self.button("Go to workspace", in: line))
        let label = try #require(Self.label("Working in \(name)", in: line))
        #expect(label.frame.width < label.fittingWidth)
        #expect(link.frame.maxX <= line.bounds.width)
        #expect(link.frame.width == link.intrinsicContentSize.width)
    }

    @Test("Details keeps its place on a card in every status")
    func detailsInEveryStatus() throws {
        var fresh = Self.urgent
        fresh.taken = nil
        var main = Self.urgent
        main.taken = Self.inMain(branch: nil)
        var done = Self.urgent
        done.taken = Self.inWorkspace(status: .working, isMerged: true)
        let card = Self.card(Self.content(Self.item([fresh, main, done])), actions: Actions())
        let edges = try Self.problems(in: card).map { problem in
            try #require(Self.button("Details", in: problem)).frame.maxX
        }
        #expect(edges.count == 3)
        #expect(Set(edges).count == 1)
    }

    // MARK: - The menu of Start agent

    private static func menuWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    private static func rows(in menu: PopupMenu) -> [MenuRowView] {
        subtree(menu).compactMap { $0 as? MenuRowView }
    }

    @Test("An item's menu offers a new workspace or the main checkout, with no header, and each row picks its place")
    func placesMenu() throws {
        for (index, place) in [InboxStartPlace.newWorkspace, .mainCheckout].enumerated() {
            var picked: [InboxStartPlace] = []
            let menu = InboxStartMenu.places { picked.append($0) }
            menu.show(in: Self.menuWindow(), anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
            let rows = Self.rows(in: menu)
            #expect(rows.map(\.item.title) == ["In new workspace", "In main checkout"])
            #expect(Self.labels(in: menu).allSatisfy { $0.stringValue != "START AGENT IN" })
            #expect(menu.frame.width == CGFloat(InboxMetrics.projectMenuWidth))
            rows[index].onPick?(false)
            #expect(picked == [place])
            #expect(menu.superview == nil, "a pick closes the menu")
        }
    }

    @Test("Without a project the menu lists projects under a header, each opening where in it; a pick says both")
    func projectsMenu() throws {
        let window = Self.menuWindow()
        let shop = URL(filePath: "/projects/shop")
        let billing = URL(filePath: "/projects/billing")
        let choices = [
            InboxProjectChoice(project: Project(root: shop, name: "shop"), note: .suggested),
            InboxProjectChoice(project: Project(root: billing, name: "billing"), note: nil),
        ]
        var picked: [String] = []
        let menu = InboxStartMenu.projects(choices) { root, place in picked.append("\(root.path) \(place)") }
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
        #expect(Self.label("START AGENT IN", in: menu) != nil)
        let rows = Self.rows(in: menu)
        #expect(rows.map(\.item.title) == ["shop", "billing"])
        #expect(rows.map(\.item.note) == ["suggested", nil])
        #expect(rows.allSatisfy { $0.item.showsMore && $0.item.submenu != nil && $0.item.action == nil })
        #expect(menu.submenuPlacement.side == .right)

        let makeSubmenu = try #require(rows[1].item.submenu)
        let submenu = makeSubmenu()
        submenu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 300, y: 100)))
        let places = Self.rows(in: submenu)
        #expect(places.map(\.item.title) == ["In new workspace", "In main checkout"])
        #expect(submenu.frame.width == CGFloat(InboxMetrics.placeMenuWidth))
        places[1].onPick?(false)
        #expect(picked == ["\(billing.path) mainCheckout"])
    }

    // MARK: - The colour of a chip

    @Test(
        "A chip's colour comes from its text alone, in the palette's order",
        arguments: [
            ("код", 3), ("внешний", 4), ("клиент", 2), ("сервер", 1),
        ]
    )
    func tagIndex(_ text: String, _ index: Int) {
        #expect(TagPalette.index(of: text) == index)
        #expect(TagPalette.color(of: text) == TagPalette.colors[index])
    }

    @Test("The palette holds the five tag colours, in their order")
    func tagColors() {
        let hexes: [UInt32] = [0x5FB5AC, 0xB39AEA, 0xE583B4, 0xC4B196, 0xB8C0C8]
        #expect(TagPalette.colors == hexes.map { RGBA(hex: $0) })
    }

    @Test("Any text lands in the palette")
    func tagIndexInRange() {
        let long = String(repeating: "код-billing-", count: 500)
        let texts = ["", " ", "a", "A", "🙂", long] + (0..<2_000).map { "tag \($0)" }
        let indices = texts.map(TagPalette.index(of:))
        #expect(indices.allSatisfy(TagPalette.colors.indices.contains))
        #expect(Set(indices).count == TagPalette.colors.count, "every colour is in use")
    }

    @Test("A chip's text has its text's colour, on a card and in a row, taken or not")
    func chipColor() throws {
        var taken = Self.problemPoint(title: "Taken", tag: "сервер")
        taken.taken = Self.inWorkspace
        let plan = [
            Self.problemPoint(title: "Free", tag: "код", repositories: ["клиент"]),
            taken,
            Self.planPoint(repositories: ["внешний"]),
        ]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        for text in ["код", "клиент", "сервер", "внешний"] {
            let label = try #require(Self.label(text, in: card))
            #expect(label.color == TagPalette.color(of: text), "\(text)")
            #expect((label.superview as? InboxRepositoryChip)?.border == Theme.Color.borderControl)
            #expect((label.superview as? InboxRepositoryChip)?.background == nil)
        }
    }
}
