import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A failure's card, a task in the queue and the menu of a row of the Inbox")
struct InboxFailureQueueTests {
    private final class Actions: InboxCardActions {
        var calls: [String] = []
        func archive(_ item: InboxItem) { calls.append("archive") }
        func restore(_ item: InboxItem) { calls.append("restore") }
        func openTerminal(of item: InboxItem) { calls.append("terminal") }
        func answer(_ item: InboxItem, label: String) {}
        func notATask(_ item: InboxItem) {}
        func runAgain(_ item: InboxItem) { calls.append("run again") }
        func openWorkspace(of item: InboxItem) {}
        func goToAgent(of item: InboxItem, point: Int) {}
        func add(_ item: InboxItem, point: Int, from button: ChromeButton) {}
        func start(_ item: InboxItem, point: Int, from button: ChromeButton, placement: PopupMenu.Placement) {}
        func undoAdd(_ item: InboxItem, point: Int) {}
        func showTools(of item: InboxItem) {}
        func showTaskLimit(of item: InboxItem) { calls.append("limit") }
        func canTurnOn(_ reason: InboxReasonRow) -> Bool { false }
        func showAllow(of block: InboxResumeBlock) {}
        func openSetup(atPath path: String) {}
        func opens(_ target: MarkdownLinkTarget) {}
        func cancelled() {}
    }

    private static let width: CGFloat = 1040

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    private static func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        subtree(view).compactMap { $0 as? T }.first
    }

    private static func item(_ kind: InboxItem.Kind, runID: UUID? = UUID(), archived: Bool = false) -> InboxItem {
        var item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Morning logs",
            projectPath: "/projects/billing",
            runID: runID,
            createdAt: Date(timeIntervalSince1970: 0),
            title: "Run failed",
            body: "",
            kind: kind
        )
        if archived { item.archivedAt = Date(timeIntervalSince1970: 10) }
        return item
    }

    private static func card(
        _ item: InboxItem,
        actions: Actions = Actions(),
        explanation: RunFailureExplanation? = nil,
        output: [RunOutputLine] = [],
        queueWait: InboxQueueWait? = nil
    ) -> InboxCardView {
        let card = InboxCardView(actions: actions)
        card.show(
            InboxCardContent(
                item: item,
                look: .of(item.kind),
                project: "billing",
                isRerunning: false,
                isRunning: false,
                block: nil,
                hasSession: false,
                sentBy: nil,
                hasProjects: true,
                explanation: explanation,
                output: output,
                queueWait: queueWait
            )
        )
        layOut(card)
        return card
    }

    private static func layOut(_ card: InboxCardView) {
        card.setFrameSize(NSSize(width: width, height: card.contentHeight(width: width)))
        card.layoutSubtreeIfNeeded()
        subtree(card).forEach { $0.layoutSubtreeIfNeeded() }
    }

    private static func title(of card: InboxCardView) throws -> String {
        let line = try #require(first(InboxTitleLine.self, in: card))
        return try #require(subtree(line).compactMap { $0 as? TextLabel }.first).stringValue
    }

    private static let raw = """
        {"type":"system","subtype":"init","model":"claude-opus"}
        {"type":"result","is_error":true,"api_error":"network_edge_blocked","api_error_status":403}
        """

    private static let blocked = RunFailureExplanation(
        title: "Network blocked before Anthropic's API (HTTP 403)",
        reason: "The request was stopped before it reached Anthropic's API.",
        whatToDo: "Check your VPN or network and run again.",
        link: RunFailureExplanation.Link(
            title: "Supported regions",
            url: URL(string: "https://www.anthropic.com/supported-countries")!
        )
    )

    @Test("A known failure is titled and explained by what happened, with What to do and its link at the end")
    func explained() throws {
        let actions = Actions()
        let failure = Self.item(
            .failure(reason: "API Error: 403", lastOutput: Self.raw, errorCode: "network_edge_blocked")
        )
        let card = Self.card(failure, actions: actions, explanation: Self.blocked)
        #expect(try Self.title(of: card) == "Network blocked before Anthropic's API (HTTP 403)")
        let reason = try #require(Self.first(InboxReasonBlock.self, in: card))
        #expect(reason.reasonText == "The request was stopped before it reached Anthropic's API.")
        #expect(reason.background == Theme.Color.statusErrorFill)
        let whatToDo = try #require(reason.whatToDo)
        #expect(whatToDo.label.stringValue == "What to do: Check your VPN or network and run again.")
        let link = try #require(whatToDo.link)
        #expect(link.title == "Supported regions ↗" && link.style == .link)
        // On the last line of the sentence, after its last word.
        #expect(link.frame.minX > whatToDo.label.frame.minX && link.frame.maxY <= whatToDo.label.frame.maxY + 1)

        let buttons = try #require(Self.first(InboxFailureButtons.self, in: card))
        #expect(buttons.buttons.map(\.title) == ["Run again"])
        let again = try #require(buttons.buttons.first)
        #expect(again.style == .primary)
        #expect(buttons.frame.minY - reason.frame.maxY == CGFloat(DesignTokens.Space.s20))
        again.onPress?()
        #expect(actions.calls == ["run again"])
    }

    @Test("A failure nobody explains keeps its title and shows the agent's text of the error, with no What to do")
    func unexplained() throws {
        let card = Self.card(Self.item(.failure(reason: "API Error: 529 overloaded", lastOutput: nil)))
        #expect(try Self.title(of: card) == "Run failed")
        let reason = try #require(Self.first(InboxReasonBlock.self, in: card))
        #expect(reason.reasonText == "API Error: 529 overloaded")
        #expect(reason.whatToDo == nil)
        #expect(Self.first(InboxOutputBlock.self, in: card) == nil)
    }

    @Test("The output is folded; open, it reads line by line, and Copy raw output copies what the run printed")
    func output() throws {
        let failure = Self.item(.failure(reason: "Broke", lastOutput: Self.raw))
        let lines = [
            RunOutputLine("session started · model claude-opus", kind: .sessionStart),
            RunOutputLine("API response: ", error: "403 network_edge_blocked"),
        ]
        let card = Self.card(failure, output: lines)
        let output = try #require(Self.first(InboxOutputBlock.self, in: card))
        let buttons = try #require(Self.first(InboxFailureButtons.self, in: card))
        #expect(output.frame.minY - buttons.frame.maxY == CGFloat(DesignTokens.Space.s28))
        #expect(output.toggle.title == "Show output · 2 events")
        #expect(output.copy.isHidden && !output.isOpen)
        let folded = card.contentHeight(width: Self.width)

        output.toggle.onPress?()
        Self.layOut(card)
        let open = try #require(Self.first(InboxOutputBlock.self, in: card))
        #expect(open.isOpen && open.toggle.title == "Hide output · 2 events")
        #expect(!open.copy.isHidden && open.copy.title == "Copy raw output")
        #expect(open.linesText == lines.map(\.text).joined(separator: "\n"))
        #expect(card.contentHeight(width: Self.width) > folded)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("inbox-raw-\(UUID().uuidString)"))
        card.pasteboard = pasteboard
        open.copy.onPress?()
        #expect(pasteboard.string(forType: .string) == Self.raw)
        pasteboard.releaseGlobally()
    }

    @Test("Only the part of a line marked as an error is red; the rest, and the same words unmarked, are not")
    func outputErrorPart() throws {
        let marked = RunOutputLine("API response: ", error: "403 network_edge_blocked")
        let unmarked = RunOutputLine("API response: 403 network_edge_blocked")
        let card = Self.card(Self.item(.failure(reason: "Broke", lastOutput: Self.raw)), output: [marked, unmarked])
        let block = try #require(Self.first(InboxOutputBlock.self, in: card))
        let shown = block.shownLines
        let colour = { (offset: Int) in
            shown.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
        }
        let text = shown.string as NSString
        let error = text.range(of: "403 network_edge_blocked")
        let errors = (0..<text.length).filter { colour($0) == Theme.Color.statusError.nsColor }
        #expect(errors == Array(error.location..<NSMaxRange(error)))
        #expect(colour(0) == Theme.Color.textTerminal.nsColor)
        #expect(colour(text.length - 1) == Theme.Color.textTerminal.nsColor)
    }

    @Test("Open output stays open as the card builds again for the same item, and folds for another")
    func outputStaysOpen() throws {
        let failure = Self.item(.failure(reason: "Broke", lastOutput: Self.raw))
        let actions = Actions()
        let card = Self.card(failure, actions: actions, output: [RunOutputLine("one")])
        try #require(Self.first(InboxOutputBlock.self, in: card)).toggle.onPress?()
        var content = InboxCardContent(
            item: failure,
            look: .of(failure.kind),
            project: "billing",
            isRerunning: true,
            isRunning: false,
            block: nil,
            hasSession: false,
            sentBy: nil,
            hasProjects: true,
            output: [RunOutputLine("one")]
        )
        card.show(content)
        #expect(try #require(Self.first(InboxOutputBlock.self, in: card)).isOpen)
        let buttons = try #require(Self.first(InboxFailureButtons.self, in: card))
        #expect(buttons.buttons.first?.isEnabled == false)
        #expect(buttons.noteText == "Running now. A new item lands here when it ends.")
        content.item = Self.item(.failure(reason: "Broke", lastOutput: Self.raw))
        card.show(content)
        #expect(try #require(Self.first(InboxOutputBlock.self, in: card)).isOpen == false)
    }

    @Test("A task in the queue says its automation's limit with Change limit, and lists the tasks that run")
    func queue() throws {
        let actions = Actions()
        var task = Self.item(.started(InboxStartedTask(title: "Add an index", status: .queued)), runID: nil)
        task.taskRequest = InboxTaskRequest(
            title: "Add an index",
            prompt: "The nightly query reads it all.",
            runID: UUID()
        )
        let running = [
            InboxRunningTask(
                item: UUID(),
                task: InboxStartedTask(title: "Export timeouts", workspace: "auto-export", status: .working)
            ),
            InboxRunningTask(
                item: UUID(),
                task: InboxStartedTask(title: "SSL check", workspace: "auto-ssl", status: .needsYou)
            ),
        ]
        let card = Self.card(task, actions: actions, queueWait: InboxQueueWait(limit: 3, running: running))
        let block = try #require(Self.first(InboxQueueBlock.self, in: card))
        #expect(
            block.note.label.stringValue
                == "Morning logs runs at most 3 tasks at once; this one starts when one of them ends."
        )
        #expect(block.border == Theme.Color.borderControl)
        #expect(block.rowTexts == ["Export timeouts · Working in auto-export", "SSL check · Needs you in auto-ssl"])
        let change = try #require(block.note.link)
        #expect(change.title == "Change limit" && change.style == .link)
        change.onPress?()
        #expect(actions.calls == ["limit"])
        // Its text is what its agent will be told.
        #expect(card.bodyView.superview === card)
        #expect(
            InboxQueueBlock.note(automation: "Morning logs", limit: 1).hasPrefix("Morning logs runs at most 1 task ")
        )
    }

    @Test("A task no longer in the queue shows how it is getting on, with no limit")
    func startedTask() {
        let task = Self.item(.started(InboxStartedTask(title: "Index", workspace: "auto-index", status: .working)))
        let card = Self.card(task)
        #expect(Self.first(InboxQueueBlock.self, in: card) == nil)
        #expect(Self.first(InboxDecisionRow.self, in: card)?.accessibilityLabel() == "Open workspace")
    }

    @Test("The context line leaves out a run that took no tokens")
    func noTokens() throws {
        var failure = Self.item(.failure(reason: "Broke", lastOutput: nil))
        failure.durationSeconds = 55
        failure.tokens = AutomationTokens(input: 0, output: 0)
        let line = try #require(Self.first(InboxContextLine.self, in: Self.card(failure)))
        #expect(line.text.hasSuffix(" · 55s"))
    }

    // MARK: - Row menu

    private static func titles(_ entries: [MenuEntry]) -> [String] {
        entries.map {
            switch $0 {
            case .item(let item): item.title
            case .divider: "—"
            default: "?"
            }
        }
    }

    private static func menu(of item: InboxItem, hasSession: Bool = false, calls: Recorder) -> [MenuEntry] {
        InboxRowMenu.entries(
            for: item,
            hasSession: hasSession,
            actions: InboxRowMenu.Actions(
                openTerminal: { calls.calls.append("terminal") },
                archive: { calls.calls.append("archive") },
                restore: { calls.calls.append("restore") },
                delete: { calls.calls.append("delete") }
            )
        )
    }

    private final class Recorder {
        var calls: [String] = []
    }

    @Test("In the Inbox a row's menu has Continue in terminal, Archive, a divider and Delete ⌘⌫")
    func inboxRowMenu() {
        let calls = Recorder()
        let entries = Self.menu(of: Self.item(.failure(reason: "Broke", lastOutput: nil)), calls: calls)
        #expect(Self.titles(entries) == ["Continue in terminal", "Archive", "—", "Delete"])
        for case .item(let item) in entries {
            #expect(item.iconColor == Theme.Color.textMuted && !item.isDestructive)
            item.action?()
        }
        guard case .item(let delete) = entries.last else { return }
        #expect(delete.key == "⌘⌫" && delete.icon == .trash)
        #expect(calls.calls == ["terminal", "archive", "delete"])
        // Delete's key is the one Settings › Keymap gives the trees' Delete.
        let rebound = InboxRowMenu.entries(
            for: Self.item(.digest),
            hasSession: false,
            actions: InboxRowMenu.Actions(openTerminal: {}, archive: {}, restore: {}, delete: {}),
            keymap: [TreeCommand.delete.rawValue: "⌥⌘⌫"]
        )
        guard case .item(let reboundDelete) = rebound.last else { return }
        #expect(reboundDelete.key == "⌥⌘⌫")

        let open = Self.menu(of: Self.item(.digest), hasSession: true, calls: calls)
        #expect(Self.titles(open).first == "Back to terminal")
        let queued = Self.item(.started(InboxStartedTask(title: "Index", status: .queued)), runID: nil)
        #expect(Self.titles(Self.menu(of: queued, calls: calls)) == ["Archive", "—", "Delete"])
    }

    @Test("In Archive a row's menu has Restore to Inbox, a divider and Delete")
    func archiveRowMenu() {
        let calls = Recorder()
        let entries = Self.menu(of: Self.item(.digest, archived: true), calls: calls)
        #expect(Self.titles(entries) == ["Restore to Inbox", "—", "Delete"])
        for case .item(let item) in entries { item.action?() }
        #expect(calls.calls == ["restore", "delete"])
    }

    @Test("A right click and a ⌃-click on a row ask for its menu; the ⌃-click selects nothing")
    func rightClick() throws {
        let row = InboxRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 50))
        var menus = 0
        var presses = 0
        row.onMenu = { _ in menus += 1 }
        row.onPress = { presses += 1 }
        let window = NSWindow(contentRect: row.frame, styleMask: [], backing: .buffered, defer: true)
        window.contentView?.addSubview(row)
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: NSPoint(x: 10, y: 10),
                    modifierFlags: flags,
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            )
        }
        row.rightMouseDown(with: try event(.rightMouseDown))
        row.mouseDown(with: try event(.leftMouseDown, .control))
        row.mouseUp(with: try event(.leftMouseUp, .control))
        #expect(menus == 2 && presses == 0)
    }
}
