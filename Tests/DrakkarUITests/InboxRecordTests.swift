import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The head of an Inbox item, its warnings and its question")
struct InboxRecordTests {
    private final class Actions: InboxCardActions {
        var calls: [String] = []
        var allows = false
        func archive(_ item: InboxItem) { calls.append("archive") }
        func restore(_ item: InboxItem) { calls.append("restore") }
        func openTerminal(of item: InboxItem) { calls.append("terminal") }
        func answer(_ item: InboxItem, label: String) { calls.append("answer \(label)") }
        func notATask(_ item: InboxItem) { calls.append("not a task") }
        func runAgain(_ item: InboxItem) { calls.append("run again") }
        func openWorkspace(of item: InboxItem) {}
        func goToAgent(of item: InboxItem, point: Int) {}
        func add(_ item: InboxItem, point: Int, from button: ChromeButton) {}
        func start(_ item: InboxItem, point: Int, from button: ChromeButton, placement: PopupMenu.Placement) {}
        func undoAdd(_ item: InboxItem, point: Int) {}
        func showTools(of item: InboxItem) { calls.append("tools") }
        func showTaskLimit(of item: InboxItem) { calls.append("limit") }
        func canTurnOn(_ reason: InboxReasonRow) -> Bool { allows }
        func showAllow(of block: InboxResumeBlock) {}
        func openSetup(atPath path: String) {}
        func opens(_ target: MarkdownLinkTarget) {}
        func cancelled() {}
    }

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    private static func item(
        _ kind: InboxItem.Kind,
        runID: UUID? = UUID(),
        archived: Bool = false,
        denied: [String] = []
    ) -> InboxItem {
        var item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Morning logs",
            projectPath: "/projects/billing",
            runID: runID,
            createdAt: Date(timeIntervalSince1970: 0),
            title: "5 problems in the night's logs",
            body: "",
            kind: kind
        )
        item.durationSeconds = 192
        item.tokens = AutomationTokens(input: 18_000, output: 400)
        item.deniedTools = denied
        if archived { item.archivedAt = Date(timeIntervalSince1970: 10) }
        return item
    }

    private static func card(
        _ item: InboxItem,
        actions: Actions = Actions(),
        width: CGFloat = 1040,
        pendingAnswer: String? = nil
    ) -> InboxCardView {
        let card = InboxCardView(actions: actions)
        card.show(
            InboxCardContent(
                item: item,
                look: .of(item.kind),
                project: "billing",
                pendingAnswer: pendingAnswer,
                isRerunning: false,
                isRunning: false,
                block: nil,
                hasSession: false,
                sentBy: nil,
                hasProjects: true
            )
        )
        card.setFrameSize(NSSize(width: width, height: card.contentHeight(width: width)))
        card.layoutSubtreeIfNeeded()
        subtree(card).forEach { $0.layoutSubtreeIfNeeded() }
        return card
    }

    private static func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        subtree(view).compactMap { $0 as? T }.first
    }

    private static func frame(of view: NSView, in holder: NSView) -> NSRect {
        view.convert(view.bounds, to: holder)
    }

    private static let report = InboxItem.Kind.report(
        plan: [InboxPlanPoint(title: "MySQL is open", severity: .urgent, summary: "Open.")],
        startedTasks: []
    )

    @Test("The context line names the kind, automation, project, time, how long and the tokens, with its icon")
    func contextLine() throws {
        let card = Self.card(Self.item(Self.report))
        let line = try #require(Self.first(InboxContextLine.self, in: card))
        let time = InboxFormat.cardTime(Date(timeIntervalSince1970: 0), now: Date())
        #expect(line.text == "Report · Morning logs · billing · \(time) · 3m 12s · 18.4k tokens")
        let icon = try #require(Self.first(IconView.self, in: line))
        #expect(icon.icon == .file && icon.color == Theme.Color.statusDone)
        #expect(Self.first(TextLabel.self, in: line)?.color == Theme.Color.textMuted)
    }

    @Test("Tokens and how long a run took read as the draft writes them: 31k, 18.4k, 1h, 1h 05m")
    func amounts() {
        #expect(InboxFormat.tokens(31_000) == "31k tokens")
        #expect(InboxFormat.tokens(18_400) == "18.4k tokens")
        #expect(InboxFormat.tokens(512) == "512 tokens")
        #expect(InboxFormat.duration(3600) == "1h")
        #expect(InboxFormat.duration(3900) == "1h 05m")
        #expect(InboxFormat.duration(185) == "3m 05s")
    }

    @Test(
        "Each kind has its word, icon and colour",
        arguments: [
            (InboxItem.Kind.digest, "Digest", Icon.list),
            (.question(options: [], answer: nil), "Question", .question),
            (.failure(reason: "Broke", lastOutput: nil), "Failed", .info),
            (.started(InboxStartedTask(title: "Index", status: .queued)), "Task", .ring),
        ]
    )
    func kindHeads(_ kind: InboxItem.Kind, _ word: String, _ icon: Icon) {
        let head = InboxKindHead.of(Self.item(kind), isAnswered: false)
        #expect(head.word == word && head.icon == icon)
    }

    @Test("An answered question reads as done, one waiting as needs you")
    func questionHead() {
        let item = Self.item(.question(options: [], answer: nil))
        #expect(InboxKindHead.of(item, isAnswered: false).color == Theme.Color.statusWaiting)
        #expect(InboxKindHead.of(item, isAnswered: true).color == Theme.Color.statusDone)
    }

    @Test("The title is md-h2; the head goes context, 8, title, 12, counts, and the numbers under the card are gone")
    func head() throws {
        let card = Self.card(Self.item(Self.report))
        let context = try #require(Self.first(InboxContextLine.self, in: card))
        let title = try #require(Self.first(InboxTitleLine.self, in: card))
        let counts = try #require(Self.first(InboxCountsLine.self, in: card))
        let label = try #require(Self.subtree(title).compactMap { $0 as? TextLabel }.first)
        #expect(label.stringValue == "5 problems in the night's logs")
        #expect(label.font == DesignTokens.Text.mdH2.nsFont && label.color == Theme.Color.textPrimary)
        #expect(context.frame.minY == CGFloat(DesignTokens.Space.s28))
        #expect(title.frame.minY - context.frame.maxY == CGFloat(DesignTokens.Space.s8))
        #expect(counts.frame.minY - title.frame.maxY == CGFloat(DesignTokens.Space.s12))
        let problem = try #require(Self.first(InboxProblemCard.self, in: card))
        #expect(problem.frame.minY - counts.frame.maxY == CGFloat(DesignTokens.Space.s28))
        let texts = Self.subtree(card).compactMap { ($0 as? TextLabel)?.stringValue }
        #expect(!texts.contains { $0.hasPrefix("Morning logs · ") }, "no line of numbers at the end")
        #expect(!Self.subtree(card).compactMap { $0 as? ChromeButton }.contains { $0.title == "Archive" })
    }

    @Test("Counts are plates: urgent red on its fill, high yellow, the rest framed")
    func plaques() throws {
        let urgent = InboxPlaque("● 2 urgent", look: .urgent)
        let high = InboxPlaque("● 1 high", look: .high)
        let normal = InboxPlaque("1 normal", look: .neutral)
        #expect(urgent.background == Theme.Color.statusErrorFill && urgent.border == nil)
        #expect(high.background == Theme.Color.promptFill && high.border == nil)
        #expect(normal.background == nil && normal.border == Theme.Color.borderControl)
        let colors = [urgent, high, normal].map { Self.first(TextLabel.self, in: $0)?.color }
        #expect(colors == [Theme.Color.statusError, Theme.Color.statusWaiting, Theme.Color.textMuted])
    }

    @Test("Continue in terminal and Archive are icons at the title's right, 4 apart, named by their tooltips")
    func recordButtons() throws {
        let actions = Actions()
        let card = Self.card(Self.item(Self.report), actions: actions)
        let title = try #require(Self.first(InboxTitleLine.self, in: card))
        let buttons = title.buttons
        #expect(buttons.map(\.toolTip) == ["Continue in terminal", "Archive"])
        #expect(buttons.map(\.icon) == [.terminal, .archive])
        #expect(buttons.allSatisfy { $0.style == .icon && $0.title.isEmpty })
        let side = CGFloat(DesignTokens.Size.controlSm)
        #expect(buttons.allSatisfy { $0.frame.size == NSSize(width: side, height: side) })
        #expect(buttons[1].frame.minX - buttons[0].frame.maxX == CGFloat(DesignTokens.Space.s4))
        #expect(buttons[1].frame.maxX == title.bounds.width)
        #expect(buttons.allSatisfy { $0.frame.midY == title.bounds.midY })
        #expect(buttons.map { $0.accessibilityLabel() } == ["Continue in terminal", "Archive"])
        buttons.forEach { $0.onPress?() }
        #expect(actions.calls == ["terminal", "archive"])
    }

    @Test("In Archive the one icon is Restore to Inbox; a task in queue has only Archive")
    func otherButtons() throws {
        let archived = Self.card(Self.item(Self.report, archived: true))
        #expect(
            try #require(Self.first(InboxTitleLine.self, in: archived)).buttons.map(\.toolTip) == ["Restore to Inbox"]
        )
        let queued = Self.card(Self.item(.started(InboxStartedTask(title: "Index", status: .queued)), runID: nil))
        #expect(try #require(Self.first(InboxTitleLine.self, in: queued)).buttons.map(\.toolTip) == ["Archive"])
    }

    @Test("The column is 760 at most, its left edge where a centred 720 began; a narrow window keeps 24 at the sides")
    func column() {
        #expect(InboxCardView.columnLeft(in: 1040) == 160)
        #expect(InboxCardView.columnWidth(in: 1040) == 760)
        #expect(InboxCardView.columnLeft(in: 700) == 24)
        #expect(InboxCardView.columnWidth(in: 700) == 652)
        let card = Self.card(Self.item(Self.report))
        let problem = Self.first(InboxProblemCard.self, in: card)
        #expect(problem?.frame.minX == 160 && problem?.frame.width == 760)
    }

    @Test("A tool the agent was refused stands under the head, before the text, with Allow in Tools where it can")
    func deniedTool() throws {
        let actions = Actions()
        actions.allows = true
        var item = Self.item(Self.report, denied: ["jira.search", "jira.search"])
        item.body = "Text."
        let card = Self.card(item, actions: actions)
        let bars = Self.subtree(card).compactMap { $0 as? InboxWarningBar }
        #expect(bars.count == 1)
        let bar = try #require(bars.first)
        #expect(
            bar.words
                == "Agent wasn't allowed to use jira.search — this report may be missing what it would have found."
        )
        #expect(bar.background == Theme.Color.promptFill && bar.border == Theme.Color.promptBorder)
        let counts = try #require(Self.first(InboxCountsLine.self, in: card))
        #expect(bar.frame.minY - counts.frame.maxY == CGFloat(DesignTokens.Space.s16))
        #expect(card.bodyView.frame.minY - bar.frame.maxY == CGFloat(DesignTokens.Space.s20))
        let allow = try #require(bar.action)
        #expect(allow.title == "Allow in Tools" && allow.style == .link)
        allow.onPress?()
        #expect(actions.calls == ["tools"])

        actions.allows = false
        let told = Self.card(Self.item(Self.report, denied: ["Edit"]), actions: actions)
        #expect(try #require(Self.first(InboxWarningBar.self, in: told)).action == nil)
    }

    @Test("A question's answers are rows in a frame, Not a task last; a click answers")
    func questionRows() throws {
        let actions = Actions()
        let options = [InboxOption(label: "billing", outcome: "Creates a task in its backlog")]
        let card = Self.card(Self.item(.question(options: options, answer: nil)), actions: actions)
        let box = try #require(Self.first(InboxOptionsBox.self, in: card))
        #expect(box.border == Theme.Color.borderControl)
        #expect(box.rows.map { $0.accessibilityLabel() } == ["billing", InboxStore.notATaskLabel])
        box.rows.forEach { $0.onPress?() }
        #expect(actions.calls == ["answer billing", "not a task"])
    }

    @Test("Once answered only the answer stays, ticked, with Sent to the agent under it")
    func answered() throws {
        let options = [
            InboxOption(label: "billing", outcome: "Creates a task in its backlog"),
            InboxOption(label: "shop", outcome: "Creates a task in its backlog"),
        ]
        let card = Self.card(Self.item(.question(options: options, answer: "shop")))
        let box = try #require(Self.first(InboxOptionsBox.self, in: card))
        #expect(box.rows.count == 1)
        let row = try #require(box.rows.first)
        #expect(row.isAnswer && row.accessibilityLabel() == "shop")
        #expect(Self.subtree(row).compactMap { $0 as? IconView }.map(\.icon) == [.check])
        let sent = try #require(
            Self.subtree(card).compactMap { $0 as? TextLabel }.first { $0.stringValue == "Sent to the agent" }
        )
        #expect(sent.color == Theme.Color.textMuted)
        #expect(sent.frame.minY - box.frame.maxY == CGFloat(DesignTokens.Space.s8))

        let pending = Self.card(Self.item(.question(options: options, answer: nil)), pendingAnswer: "billing")
        #expect(try #require(Self.first(InboxOptionsBox.self, in: pending)).rows.count == 1)
    }

    @Test("The Inbox segment shows its number apart from its word, muted, body-coloured when chosen")
    func segmentCount() throws {
        let control = SegmentedControl([Segment("Inbox"), Segment("Archive")], selectedIndex: 1, size: .compact)
        let plain = control.fittingSize.width
        control.setCount(3, at: 0)
        control.frame = NSRect(origin: .zero, size: control.fittingSize)
        control.layoutSubtreeIfNeeded()
        let segments = Self.subtree(control).filter { $0.accessibilityRole() == .radioButton }
        #expect(segments.map { $0.accessibilityLabel() } == ["Inbox 3", "Archive"])
        let labels = Self.subtree(segments[0]).compactMap { $0 as? TextLabel }
        let word = try #require(labels.first { $0.stringValue == "Inbox" })
        let count = try #require(labels.first { $0.stringValue == "3" })
        #expect(count.font == word.font)
        #expect(count.color == Theme.Color.textMuted)
        let gap = (count.frame.minX + 2) - (word.frame.minX + word.fittingWidth - 2)
        #expect(abs(gap - CGFloat(DesignTokens.Space.s6)) <= 1)
        #expect(control.fittingSize.width > plain)
        control.selectedIndex = 0
        #expect(count.color == Theme.Color.textBody)
        control.setCount(nil, at: 0)
        #expect(segments[0].accessibilityLabel() == "Inbox")
        #expect(control.fittingSize.width == plain)
    }

    @Test("Icon buttons are 26 square and muted, a quiet action small and muted with no padding")
    func buttonStyles() {
        let icon = ChromeButton(icon: .archive, style: .icon)
        let side = CGFloat(DesignTokens.Size.controlSm)
        #expect(icon.intrinsicContentSize == NSSize(width: side, height: side))
        #expect(icon.iconSize == 16)
        icon.toolTip = "Archive"
        #expect(icon.accessibilityLabel() == "Archive")
        let quiet = ChromeButton("Undo", style: .quiet)
        let words = ("Undo" as NSString).size(withAttributes: [.font: DesignTokens.Text.small.nsFont]).width
        #expect(quiet.intrinsicContentSize.width == ceil(words))
    }
}
