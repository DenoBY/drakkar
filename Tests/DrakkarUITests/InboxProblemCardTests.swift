import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The cards of a report's problems and its tasks")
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
        func add(_ item: InboxItem, point: Int, from button: ChromeButton) {}
        func start(_ item: InboxItem, point: Int, from button: ChromeButton, placement: PopupMenu.Placement) {
            started.append(point)
            placements.append(placement)
            starters.append(button)
        }
        func undoAdd(_ item: InboxItem, point: Int) { undone.append(point) }
        func showTools(of item: InboxItem) {}
        func showTaskLimit(of item: InboxItem) {}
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

    private static func tasks(in card: NSView) -> [InboxTaskRow] {
        subtree(card).compactMap { $0 as? InboxTaskRow }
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

    // The frame of the view in the holder's coordinates.
    private static func frame(of view: NSView, in holder: NSView) -> NSRect {
        view.convert(view.bounds, to: holder)
    }

    private static func y(of view: NSView, in card: NSView) -> CGFloat {
        frame(of: view, in: card).minY
    }

    private static func x(of view: NSView, in card: NSView) -> CGFloat {
        frame(of: view, in: card).minX
    }

    // The metrics of tokens are Double, and `#expect` compares a CGFloat with a Double as unequal.
    private static let padding = CGFloat(InboxProblemCardMetrics.padding)
    private static let inset = CGFloat(InboxPartMetrics.labelInset)

    @Test("A point of only title and detail is a task under Tasks, with its quiet actions in their order")
    func plainPointStays() throws {
        let actions = Actions()
        let plan = [InboxPlanPoint(title: "Fix the 500", detail: "On export")]
        let card = Self.card(Self.content(Self.item(plan)), actions: actions)
        #expect(Self.problems(in: card).isEmpty)
        let row = try #require(Self.tasks(in: card).first)
        #expect(Self.subtree(card).compactMap { $0 as? InboxGroupHead }.count == 1)
        #expect(Self.label("Tasks", in: card) != nil)
        #expect(Self.label("PLAN", in: card) == nil)
        #expect(Self.label("On export", in: row) != nil)
        #expect(Self.button("Details", in: card) == nil)
        let counts = try #require(Self.subtree(card).compactMap { $0 as? InboxCountsLine }.first)
        #expect(counts.plaques.map(\.text) == ["1 task"])
        let add = try #require(Self.button("Add to Backlog", in: row))
        let start = try #require(Self.button("Start agent", in: row))
        #expect(Self.x(of: start, in: row) < Self.x(of: add, in: row))
        #expect(start.style == .quiet && add.style == .quiet)
    }

    @Test("Counts, groups in the report's order with their heads, urgent first, the tasks after the cards")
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
        let counts = try #require(Self.subtree(card).compactMap { $0 as? InboxCountsLine }.first)
        #expect(counts.plaques.map(\.text) == ["● 1 urgent", "3 normal", "1 task"])
        let titles = ["no group", "Prod", "MySQL is open", "normal", "Landing", "landing", "Tasks", "plain"]
        var last = Self.y(of: counts, in: card)
        for title in titles {
            let label = try #require(Self.label(title, in: card), "\(title)")
            let y = Self.y(of: label, in: card)
            #expect(y > last, "\(title)")
            last = y
        }
    }

    @Test("A card's lines as the draft: title 20, what is wrong, Fix: and what to do 18 each, code mono text-primary")
    func cardLines() throws {
        let point = InboxPlanPoint(
            title: "500 on export",
            severity: .urgent,
            tag: "export",
            summary: "`InvoiceExporter` reads a gone customer.",
            solution: "Skip them."
        )
        let card = Self.card(Self.content(Self.item([point])), actions: Actions())
        let problem = try #require(Self.problems(in: card).first)
        // 16, title 20, 6, what is wrong 18, 6, Fix: 18, what to do 18, 12, the actions 18, 16.
        #expect(problem.frame.height == 148)
        let summary = try #require(Self.subtree(problem).compactMap { $0 as? SelectableText }.first)
        let code = summary.attributedString().attributes(at: 0, effectiveRange: nil)
        #expect((code[.font] as? NSFont)?.pointSize == DesignTokens.Text.small.nsFont.pointSize)
        #expect((code[.foregroundColor] as? NSColor) == Theme.Color.textPrimary.nsColor)
    }

    @Test("Groups are 24 apart, a group's head 12 over its first card, cards 12 apart")
    func rhythm() throws {
        let plan = [
            InboxPlanPoint(title: "first", group: "Prod", severity: .urgent, summary: "A"),
            InboxPlanPoint(title: "second", group: "Prod", severity: .normal, summary: "B"),
            InboxPlanPoint(title: "third", group: "Landing", severity: .normal, summary: "C"),
        ]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        let cards = Self.problems(in: card).map { Self.frame(of: $0, in: card) }
        let heads = Self.subtree(card).compactMap { $0 as? InboxGroupHead }.map { Self.frame(of: $0, in: card) }
        #expect(cards.count == 3 && heads.count == 2)
        #expect(cards[0].minY - heads[0].maxY == CGFloat(DesignTokens.Space.s12))
        #expect(cards[1].minY - cards[0].maxY == CGFloat(DesignTokens.Space.s12))
        #expect(heads[1].minY - cards[1].maxY == CGFloat(DesignTokens.Space.s24))
        #expect(cards[2].minY - heads[1].maxY == CGFloat(DesignTokens.Space.s12))
    }

    @Test("Only the severities that occur are counted, then a dot and the tasks")
    func zeroCount() throws {
        func texts(_ counts: InboxPlanLayout.Counts?, tasks: Int = 0) -> [String] {
            InboxCountsLine.plaques(of: counts, tasks: tasks).map(\.text)
        }
        #expect(texts(.init(urgent: 0, high: 0, normal: 8)) == ["8 normal"])
        #expect(texts(.init(urgent: 2, high: 0, normal: 0)) == ["● 2 urgent"])
        #expect(texts(.init(urgent: 2, high: 0, normal: 8)) == ["● 2 urgent", "8 normal"])
        #expect(texts(.init(urgent: 0, high: 1, normal: 2)) == ["● 1 high", "2 normal"])
        #expect(
            texts(.init(urgent: 2, high: 2, normal: 1), tasks: 1) == ["● 2 urgent", "● 2 high", "1 normal", "1 task"]
        )
        #expect(texts(nil, tasks: 3) == ["3 tasks"])
        #expect(InboxCountsLine(counts: nil, tasks: 0) == nil)
        let looks = InboxCountsLine.plaques(of: .init(urgent: 1, high: 1, normal: 1), tasks: 1).map(\.look)
        #expect(looks == [.urgent, .high, .neutral, .neutral])

        let line = try #require(InboxCountsLine(counts: .init(urgent: 1, high: 0, normal: 0), tasks: 2))
        line.frame = NSRect(x: 0, y: 0, width: 400, height: 20)
        line.layoutSubtreeIfNeeded()
        let dot = try #require(Self.label("·", in: line))
        let plaques = line.plaques
        #expect(plaques[0].frame.maxX < dot.frame.minX && dot.frame.maxX < plaques[1].frame.minX)
        #expect(Self.label("·", in: try #require(InboxCountsLine(counts: nil, tasks: 2))) == nil)
        let alone = try #require(InboxCountsLine(counts: .init(urgent: 1, high: 0, normal: 2), tasks: 0))
        #expect(Self.label("·", in: alone) == nil)
    }

    @Test("Urgent has a red left edge, high a yellow one, normal none; the title is primary in each")
    func levels() throws {
        let plan = [
            Self.urgent,
            InboxPlanPoint(title: "soon", group: "Prod", severity: .high, summary: "Text"),
            InboxPlanPoint(title: "calm", detail: "More", group: "Prod", summary: "Text"),
        ]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        let cards = Self.problems(in: card)
        #expect(cards.map(\.edgeColor) == [Theme.Color.statusError, Theme.Color.statusWaiting, nil])
        for (problem, title) in zip(cards, ["MySQL is open", "soon", "calm"]) {
            #expect(Self.label(title, in: problem)?.color == Theme.Color.textPrimary, "\(title)")
            #expect(problem.background == Theme.Color.surfaceChrome && problem.border == Theme.Color.borderDivider)
            #expect(!Self.subtree(problem).contains { $0 is StatusDotView }, "\(title): no dot")
        }
        let edge = try #require(Self.subtree(cards[0]).first { $0 is InboxLevelEdge })
        #expect(edge.frame == NSRect(x: 0, y: 0, width: 3, height: cards[0].bounds.height))
        #expect(cards[0].subviews.last === edge, "over the border and all else")
    }

    @Test("Title, then what is wrong, then Fix: and what to do; Details at the left, the quiet actions at the right")
    func look() throws {
        let card = Self.card(Self.content(Self.item([Self.urgent])), actions: Actions())
        let first = try #require(Self.problems(in: card).first)
        #expect(Self.label("#server", in: first) != nil)
        let texts = Self.subtree(first).compactMap { $0 as? SelectableText }.map(\.text)
        #expect(texts == ["Open to the internet.", "Fix:\nClose the port."])
        let start = try #require(first.startButton)
        let add = try #require(first.addButton)
        let details = try #require(Self.button("Details", in: first))
        #expect(Self.x(of: details, in: first) < Self.x(of: start, in: first))
        #expect(Self.x(of: start, in: first) < Self.x(of: add, in: first))
        #expect(start.style == .quiet && add.style == .quiet && details.style == .plain)
        #expect(details.textColor == Theme.Color.textMuted && details.hoverTextColor == Theme.Color.textBody)
    }

    @Test("Fix: stands on a line of its own, muted and small; what to do starts under it, with no indent")
    func fixOnItsOwnLine() throws {
        let long = String(repeating: "Close the port and move the database behind the bastion. ", count: 6)
        var point = Self.urgent
        point.solution = long
        let problem = Self.problem(point, width: 500)
        let fix = try #require(Self.subtree(problem).compactMap { $0 as? SelectableText }.last)
        let storage = try #require(fix.textStorage)
        #expect(storage.string.hasPrefix(InboxProblemCardMetrics.fixLabel + "\n"))
        let style = storage.attribute(.paragraphStyle, at: storage.length - 1, effectiveRange: nil) as? NSParagraphStyle
        #expect((style?.headIndent ?? 0) == 0)
        #expect(fix.frame.height > fix.height(forWidth: .greatestFiniteMagnitude), "it wraps")
        let labelColor = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(labelColor == Theme.Color.textMuted.nsColor)
        let labelFont = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(labelFont == DesignTokens.Text.small.nsFont)
    }

    @Test("Padding 16; title to what is wrong 6, to Fix: 6, Fix: to the actions 12")
    func gaps() throws {
        let problem = Self.problem(Self.problemPoint(title: "Short"), width: 700)
        let texts = Self.subtree(problem).compactMap { $0 as? SelectableText }
        let title = try #require(Self.label("Short", in: problem))
        #expect(title.frame.minY == Self.padding)
        #expect(title.frame.minX == Self.padding - Self.inset)
        #expect(texts[0].frame.minY - title.frame.maxY == CGFloat(DesignTokens.Space.s6))
        #expect(texts[1].frame.minY - texts[0].frame.maxY == CGFloat(DesignTokens.Space.s6))
        let actions = try #require(problem.actions)
        #expect(actions.frame.minY - texts[1].frame.maxY == CGFloat(DesignTokens.Space.s12))
        #expect(problem.bounds.height - actions.frame.maxY == Self.padding)
    }

    @Test("Details stands at the card's left on the line of the actions, which end at the right edge, taken or not")
    func detailsAtTheLeft() throws {
        var agent = Self.urgent
        agent.taken = .init(project: "billing", workspace: "fix-it", workspacePath: "/ws", projectPath: "/p")
        var backlog = Self.urgent
        backlog.taken = .init(project: "billing", backlogTask: 3, projectPath: "/p")
        let card = Self.card(Self.content(Self.item([Self.urgent, agent, backlog])), actions: Actions())
        let cards = Self.problems(in: card)
        #expect(cards.count == 3)
        for (index, problem) in cards.enumerated() {
            let details = try #require(Self.button("Details", in: problem))
            #expect(details.frame.minX == Self.padding)
            let right: NSView = try #require(
                index == 0 ? problem.actions : Self.subtree(problem).first { $0 is InboxTakenLine }
            )
            #expect(details.frame.minY == right.frame.minY, "on the same line")
            #expect(right.frame.maxX == problem.bounds.width - Self.padding)
            #expect(details.frame.maxX < right.frame.minX, "clear of what stands right of it")
        }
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
        for view in Self.labels(in: problem) where view.superview === problem {
            #expect(view.frame.maxX <= problem.bounds.maxX - Self.padding + Self.inset)
            #expect(view.frame.maxY <= problem.bounds.maxY)
        }
        let start = Self.frame(of: try #require(problem.startButton), in: problem)
        let chip = try #require(Self.chips(in: problem).first)
        #expect(chip.frame.maxY <= start.minY)
        #expect(chip.frame.maxX <= problem.bounds.maxX - Self.padding)
        #expect(start.maxY <= problem.bounds.maxY)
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
        let start = try #require(cards[0].actions)
        let frame = start.frame
        details.onPress?()
        Self.laidOut(card)
        #expect(Self.pages(in: card) == 2)
        #expect(details.icon == .chevronDown)
        #expect(start.frame == frame, "the actions stay where they were")
        let divider = try #require(
            Self.subtree(cards[0]).first { ($0 as? Surface)?.background == Theme.Color.borderDivider }
        )
        #expect(divider.frame.minY - frame.maxY == CGFloat(DesignTokens.Space.s12))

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

    @Test("A taken problem keeps its edge and text and says where it went in place of its actions")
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
        #expect(first.edgeColor == Theme.Color.statusError)
        #expect(Self.label("MySQL is open", in: first)?.color == Theme.Color.textPrimary)
        #expect(Self.subtree(first).compactMap { $0 as? SelectableText }.count == 2)
        #expect(Self.label("Working in fix-it", in: first) != nil)
        #expect(Self.button("Go to workspace", in: first) != nil)
        #expect(Self.button("Details", in: first) != nil)
        #expect(first.actions == nil)
        #expect(Self.button("Start agent", in: first) == nil)
        #expect(Self.label("#server", in: first) != nil)
        #expect(Self.label("In billing backlog", in: cards[1]) != nil)
        #expect(Self.button("Undo", in: cards[1]) != nil)
    }

    @Test("A report without a project opens a menu from both actions")
    func noProject() throws {
        let actions = Actions()
        let card = Self.card(Self.content(Self.item([Self.urgent], project: nil)), actions: actions)
        #expect(Self.button("Start agent", in: card)?.trailingIcon == .chevronDown)
        #expect(Self.button("Add to Backlog", in: card)?.trailingIcon == .chevronDown)
        Self.button("Start agent", in: card)?.onPress?()
        #expect(actions.started == [0])
    }

    @Test("With a project only Start agent wears the chevron of a menu, on a card and in a task")
    func withProject() throws {
        let plan = [Self.urgent, InboxPlanPoint(title: "plain", detail: "Step")]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        let problem = try #require(Self.problems(in: card).first)
        let row = try #require(Self.tasks(in: card).first)
        #expect(problem.startButton?.trailingIcon == .chevronDown)
        #expect(problem.addButton?.trailingIcon == nil)
        #expect(row.startButton?.trailingIcon == .chevronDown)
        #expect(row.addButton?.trailingIcon == nil)
    }

    @Test("The menu of Start agent hangs under it: from its left on a card, from its right in a task")
    func startMenuPlacement() throws {
        let actions = Actions()
        let plan = [Self.urgent, InboxPlanPoint(title: "plain", detail: "Step")]
        let card = Self.card(Self.content(Self.item(plan)), actions: actions)
        let problem = try #require(Self.problems(in: card).first)
        let row = try #require(Self.tasks(in: card).first)
        problem.startButton?.onPress?()
        row.startButton?.onPress?()
        #expect(actions.placements == [.belowLeading, .belowTrailing])
        #expect(actions.starters.first === problem.startButton)
        #expect(actions.starters.last === row.startButton)
    }

    @Test("While a point is being taken only its own actions are off, on a card and in a task")
    func buttonsOff() throws {
        let actions = Actions()
        let plan = [
            Self.urgent, InboxPlanPoint(title: "calm", group: "Prod", summary: "Text"),
            InboxPlanPoint(title: "plain", detail: "Step"),
            InboxPlanPoint(title: "other", detail: "Step"),
        ]
        let card = Self.card(Self.content(Self.item(plan), taking: [0, 2]), actions: actions)
        let cards = Self.problems(in: card)
        #expect(cards[0].startButton?.isEnabled == false)
        #expect(cards[0].addButton?.isEnabled == false)
        #expect(Self.button("Details", in: cards[0])?.isEnabled == true)
        #expect(cards[1].startButton?.isEnabled == true)
        let rows = Self.tasks(in: card)
        #expect(rows[0].startButton?.isEnabled == false)
        #expect(rows[0].addButton?.isEnabled == false)
        #expect(rows[1].startButton?.isEnabled == true)
    }

    @Test("A refusal stands at its point: under a card's actions and in a task, with no box at the card's end")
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
        let start = Self.frame(of: try #require(cards[0].startButton), in: cards[0])
        #expect(line.frame.minY >= start.maxY)
        #expect(line.frame.maxY <= cards[0].bounds.maxY)
        #expect(Self.label(reason, in: cards[1]) == nil)
        #expect(!Self.subtree(card).contains { $0 is InboxDecisionBox })

        let row = try #require(Self.tasks(in: card).first)
        row.layoutSubtreeIfNeeded()
        let inRow = try #require(Self.label(reason, in: row)?.superview)
        #expect(inRow.frame.maxY <= row.bounds.maxY)
        #expect(!inRow.frame.intersects(try #require(Self.label("Step", in: row)).frame))
    }

    @Test("The quiet actions are muted, body-coloured while the pointer is on their card or task")
    func quietActionsLight() throws {
        let plan = [Self.urgent, InboxPlanPoint(title: "plain", detail: "Step")]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        let problem = try #require(Self.problems(in: card).first)
        let row = try #require(Self.tasks(in: card).first)
        let event = try #require(
            NSEvent.enterExitEvent(
                with: .mouseEntered,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )
        )
        for (holder, actions) in [(problem as NSView, problem.actions), (row, row.actions)] {
            let quiet = try #require(actions)
            #expect(quiet.startButton.textColor == nil && quiet.addButton.textColor == nil)
            holder.mouseEntered(with: event)
            #expect(quiet.startButton.textColor == Theme.Color.textBody)
            #expect(quiet.addButton.textColor == Theme.Color.textBody)
            holder.mouseExited(with: event)
            #expect(quiet.startButton.textColor == nil)
        }
    }

    // MARK: - Chips of a card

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

    private static func chips(in view: NSView) -> [InboxChip] {
        subtree(view).compactMap { $0 as? InboxChip }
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

    @Test("The tag and repositories follow the title, 8 after its last letter and 8 apart, on its middle")
    func chipsAfterTitle() throws {
        let card = Self.problem(Self.problemPoint(title: "Short", tag: "code", repositories: ["billing"]), width: 700)
        let chips = Self.chips(in: card)
        #expect(chips.map(\.kind) == [.tag("code"), .repository("billing")])
        let title = try #require(Self.label("Short", in: card))
        let gap = CGFloat(DesignTokens.Space.s8)
        #expect(chips[0].frame.minX - (title.frame.maxX - Self.inset) == gap)
        #expect(chips[1].frame.minX - chips[0].frame.maxX == gap)
        #expect(chips.allSatisfy { abs($0.frame.midY - title.frame.midY) <= 1 })
    }

    @Test("A title that doesn't fit wraps, and its chip follows its last word, inside the card")
    func titleWrapsBeforeChips() throws {
        let width: CGFloat = 700
        let card = Self.problem(Self.problemPoint(title: Self.longTitle, tag: "code"), width: width)
        let chip = try #require(Self.chips(in: card).first)
        let title = try #require(Self.label(Self.longTitle, in: card))
        #expect(title.frame.height > title.fittingHeight(width: .greatestFiniteMagnitude))
        #expect(chip.frame.maxX <= width - Self.padding)
        #expect(chip.frame.midY > title.frame.midY, "on the title's last line")
        #expect(chip.frame.minY < title.frame.maxY)
        let end = InboxTitleFlow.lastLineEnd(of: title.attributedStringValue, width: title.frame.width)
        #expect(chip.frame.minX == title.frame.minX + end + CGFloat(DesignTokens.Space.s8))
    }

    @Test("Chips that don't fit after the last word go under the title and wrap inside the card")
    func chipsGoUnderTitle() throws {
        let width: CGFloat = 300
        let names = ["billing-service", "payments-gateway", "notifications"]
        let card = Self.problem(Self.problemPoint(title: Self.longTitle, repositories: names), width: width)
        let chips = Self.chips(in: card)
        let title = try #require(Self.label(Self.longTitle, in: card))
        #expect(chips[0].frame.minX == Self.padding)
        #expect(chips[0].frame.minY >= title.frame.maxY)
        #expect(chips.allSatisfy { $0.frame.maxX <= width - Self.padding })
        #expect(Set(chips.map(\.frame.minY)).count > 1, "the chips wrap")
        let text = try #require(Self.subtree(card).compactMap { $0 as? SelectableText }.first)
        let lowest = try #require(chips.map(\.frame.maxY).max())
        #expect(text.frame.minY - lowest == CGFloat(DesignTokens.Space.s6), "6 under the chips' last line")
    }

    @Test("A suggested project follows the title as a chip of its own")
    func suggestedChip() throws {
        var point = Self.problemPoint(title: "VAT")
        point.suggestedProject = "billing"
        let card = Self.problem(point, width: 700)
        let chip = try #require(Self.chips(in: card).first)
        #expect(chip.kind == .suggested("billing"))
        #expect(Self.label("suggested", in: chip) != nil)
        #expect(Self.subtree(chip).compactMap { $0 as? IconView }.map(\.icon) == [.folder])
    }

    // MARK: - Tasks

    private static func row(
        _ point: InboxPlanPoint,
        width: CGFloat,
        link: InboxPlanPoint.Taken.Link? = nil
    ) -> InboxTaskRow {
        let row = InboxTaskRow(point: point, needsProject: false, link: link)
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

    @Test("A task's repositories stand under its detail, 6 below and 6 apart, each with a folder")
    func taskChipsUnderDetail() throws {
        let row = Self.row(Self.planPoint(), width: 700)
        let chips = Self.chips(in: row)
        #expect(chips.map(\.kind) == [.repository("billing"), .repository("shop")])
        let detail = try #require(Self.label("On export", in: row))
        let gap = CGFloat(DesignTokens.Space.s6)
        #expect(chips[0].frame.minY - detail.frame.maxY == gap)
        #expect(chips[0].frame.minX == 0)
        #expect(chips[1].frame.minX - chips[0].frame.maxX == gap)
        for chip in chips {
            #expect(Self.subtree(chip).compactMap { $0 as? IconView }.map(\.icon) == [.folder])
            #expect(Self.labels(in: chip).allSatisfy { $0.color == Theme.Color.textMuted })
        }
    }

    @Test("A task's actions stand at the row's right on its title's line; the text ends 12 before them")
    func taskActionsAtTheRight() throws {
        let width: CGFloat = 700
        let row = Self.row(Self.planPoint(repositories: []), width: width)
        let actions = try #require(row.actions)
        let title = try #require(Self.label("Fix the 500", in: row))
        #expect(actions.frame.maxX == width)
        #expect(actions.frame.minY == 0)
        #expect(actions.frame.minX - (title.frame.maxX - Self.inset) == CGFloat(DesignTokens.Space.s12))
        row.addButton?.title = "Add it to the Backlog of this project now"
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        #expect(actions.frame.minX - (title.frame.maxX - Self.inset) == CGFloat(DesignTokens.Space.s12))
    }

    @Test("The title and detail of a task stay 2 apart, the detail muted")
    func taskDetailGap() throws {
        let row = Self.row(Self.planPoint(), width: 700)
        let title = try #require(Self.label("Fix the 500", in: row))
        let detail = try #require(Self.label("On export", in: row))
        #expect(detail.frame.minY - title.frame.maxY == CGFloat(DesignTokens.Space.s2))
        #expect(title.color == Theme.Color.textPrimary)
        #expect(
            detail.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                == Theme.Color.textMuted.nsColor
        )
    }

    @Test("A narrow task keeps its text, chips and actions inside and apart")
    func taskNarrow() throws {
        let width: CGFloat = 360
        let title = String(repeating: "Retry the payment webhook ", count: 3)
        let names = ["billing-service", "payments-gateway"]
        let row = Self.row(Self.planPoint(title: title, repositories: names), width: width)
        let label = try #require(Self.label(title, in: row))
        let actions = try #require(row.actions)
        #expect(label.frame.width > 0)
        #expect(label.frame.height > label.fittingHeight(width: .greatestFiniteMagnitude), "it wraps")
        #expect(actions.frame.maxX <= width)
        #expect(label.frame.maxX - Self.inset < actions.frame.minX)
        for chip in Self.chips(in: row) {
            #expect(chip.frame.maxX < actions.frame.minX)
            #expect(chip.frame.maxY <= row.bounds.maxY)
        }
    }

    @Test("A taken task has its line at the right in place of the actions; its chips stay under the text")
    func taskTaken() throws {
        let width: CGFloat = 700
        var point = Self.planPoint()
        point.taken = .init(project: "billing", workspace: "fix-it", workspacePath: "/ws", projectPath: "/p")
        let row = Self.row(point, width: width, link: .workspace)
        #expect(row.actions == nil)
        #expect(Self.button("Add to Backlog", in: row) == nil)
        let line = try #require(Self.subtree(row).first { $0 is InboxTakenLine })
        #expect(line.frame.maxX == width)
        #expect(line.frame.minY == 0)
        let chips = Self.chips(in: row)
        #expect(chips.allSatisfy { $0.frame.maxX < line.frame.minX && $0.frame.minY > line.frame.maxY })
    }

    @Test("Tasks have no frame and no numbers, a line between each two, 12 off each")
    func taskList() throws {
        let plan = [
            Self.planPoint(title: "one"), Self.planPoint(title: "two"), Self.planPoint(title: "three"),
        ]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        let list = try #require(Self.subtree(card).compactMap { $0 as? InboxTaskList }.first)
        #expect(!Self.subtree(card).contains { $0 is InboxDecisionBox })
        #expect(Self.labels(in: list).allSatisfy { Int($0.stringValue) == nil })
        let lines = list.subviews.compactMap { $0 as? Surface }.filter { $0.background == Theme.Color.borderDivider }
        #expect(lines.count == 2)
        let rows = list.rows
        let pad = CGFloat(InboxMetrics.taskPadding)
        #expect(rows[0].frame.minY == 0)
        for index in 0..<2 {
            #expect(lines[index].frame.minY - rows[index].frame.maxY == pad)
            #expect(rows[index + 1].frame.minY - lines[index].frame.maxY == pad)
            #expect(lines[index].frame.width == list.bounds.width)
        }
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

    @Test("The line of a point says what its agent does and links to it, on a card and in a task")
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
                try #require(Self.tasks(in: card).first),
            ]
            for holder in holders {
                let line = try #require(Self.subtree(holder).compactMap { $0 as? InboxTakenLine }.first)
                let name = status.testDescription
                #expect(Self.labels(in: line).map(\.stringValue).contains(status.words), "\(name)")
                #expect(Self.label(status.words, in: line)?.color == Theme.Color.textBody, "\(name)")
                #expect(Self.buttons(in: line).map(\.title) == (status.link.map { [$0] } ?? []), "\(name)")
                #expect(Self.buttons(in: line).allSatisfy { $0.style == .quiet }, "\(name)")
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
        #expect(line.frame.width <= 200, "the text of the task keeps half the row")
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
        let places = try Self.problems(in: card).map { problem in
            try #require(Self.button("Details", in: problem)).frame.origin
        }
        #expect(places.count == 3)
        #expect(Set(places.map(\.x)).count == 1)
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

    @Test("An item's menu offers a new workspace or the main checkout, each saying what it means, and picks its place")
    func placesMenu() throws {
        for (index, place) in [InboxStartPlace.newWorkspace, .mainCheckout].enumerated() {
            var picked: [InboxStartPlace] = []
            let menu = InboxStartMenu.places(in: "drakkar", branch: "develop") { picked.append($0) }
            menu.show(in: Self.menuWindow(), anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
            let rows = Self.rows(in: menu)
            #expect(rows.map(\.item.title) == ["New workspace", "Main checkout"])
            #expect(
                rows.map(\.item.subtitle) == [
                    "Own copy and branch — merge when it's done", "Works right in drakkar, on your current branch",
                ]
            )
            #expect(rows.map(\.item.note) == [nil, "develop"])
            #expect(rows.map(\.item.icon) == [.workspaces, .branch])
            #expect(Self.labels(in: menu).allSatisfy { $0.stringValue != "START AGENT IN" })
            #expect(menu.frame.width == CGFloat(InboxMetrics.placeMenuWidth))
            #expect(rows.allSatisfy { $0.frame.height == MenuRowView.height(of: $0.item) })
            #expect(rows.allSatisfy { $0.frame.height > Metrics.menuRowHeight }, "a row grows for its second line")
            rows[index].onPick?(false)
            #expect(picked == [place])
            #expect(menu.superview == nil, "a pick closes the menu")
        }
    }

    @Test("A row's second line stands under its title, muted, and reads in body colour while the row is lit")
    func twoLineRow() throws {
        let menu = InboxStartMenu.places(in: "drakkar", branch: nil) { _ in }
        menu.show(in: Self.menuWindow(), anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
        let row = try #require(Self.rows(in: menu).first)
        row.layoutSubtreeIfNeeded()
        let title = try #require(Self.label("New workspace", in: row))
        let second = try #require(Self.label("Own copy and branch — merge when it's done", in: row))
        #expect(second.frame.minY >= title.frame.maxY)
        #expect(second.frame.minX == title.frame.minX)
        #expect(second.frame.maxY <= row.bounds.maxY)
        #expect(second.color == Theme.Color.textMuted)
        row.isHighlighted = true
        #expect(second.color == Theme.Color.textBody)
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
        let menu = InboxStartMenu.projects(
            choices,
            branch: { $0 == billing ? "main" : nil },
            pick: { root, place in picked.append("\(root.path) \(place)") }
        )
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
        #expect(places.map(\.item.title) == ["New workspace", "Main checkout"])
        #expect(places.last?.item.subtitle == "Works right in billing, on your current branch")
        #expect(places.last?.item.note == "main")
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

    @Test("A tag is mono in its text's colour after #; a repository muted with a folder; both framed, unfilled")
    func chipColor() throws {
        var taken = Self.problemPoint(title: "Taken", tag: "сервер")
        taken.taken = Self.inWorkspace
        let plan = [
            Self.problemPoint(title: "Free", tag: "код", repositories: ["клиент"]),
            taken,
            Self.planPoint(repositories: ["внешний"]),
        ]
        let card = Self.card(Self.content(Self.item(plan)), actions: Actions())
        for text in ["код", "сервер"] {
            let label = try #require(Self.label("#\(text)", in: card))
            #expect(label.color == TagPalette.color(of: text), "\(text)")
            #expect(label.font == DesignTokens.Text.monoSmall.nsFont, "\(text)")
        }
        for text in ["клиент", "внешний"] {
            let label = try #require(Self.label(text, in: card))
            #expect(label.color == Theme.Color.textMuted, "\(text)")
        }
        for chip in Self.chips(in: card) {
            #expect(chip.border == Theme.Color.borderControl)
            #expect(chip.background == nil)
        }
    }
}
