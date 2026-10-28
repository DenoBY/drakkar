import AppKit
import DrakkarCore
import DrakkarUI
import Testing

@Test("SVG paths with lines, curves and arcs fill the expected box on the 24-point grid")
func svgBounds() {
    let box = SVGPath.path("M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z")
        .boundingBoxOfPath
    #expect(abs(box.minX - 3) < 0.01 && abs(box.maxX - 21) < 0.01)
    #expect(abs(box.minY - 5) < 0.01 && abs(box.maxY - 19) < 0.01)
    let circle = SVGPath.path("M18 11a7 7 0 1 1-14 0 7 7 0 0 1 14 0z").boundingBoxOfPath
    #expect(abs(circle.width - 14) < 0.1 && abs(circle.height - 14) < 0.1)
}

@Test("Arc flags written without separators parse, as the boards write them")
func svgCompactFlags() {
    let box = SVGPath.path("M21 6a3 3 0 1 1-6 0 3 3 0 0 1 6 0").boundingBoxOfPath
    #expect(abs(box.width - 6) < 0.1 && abs(box.height - 6) < 0.1)
}

@Test("Numbers after a closepath end the path instead of looping")
func svgNumbersAfterClose() {
    let box = SVGPath.path("M3 3h4v4z 9 9").boundingBoxOfPath
    #expect(abs(box.width - 4) < 0.01 && abs(box.height - 4) < 0.01)
}

@MainActor
@Test("Accessibility presses a button only while it is enabled, and toggles a checkbox")
func accessibilityPress() {
    var presses = 0
    let button = ChromeButton("Run", style: .secondary)
    button.onPress = { presses += 1 }
    #expect(button.accessibilityPerformPress())
    button.isEnabled = false
    #expect(!button.accessibilityPerformPress())
    #expect(presses == 1)

    var changes: [Bool] = []
    let checkbox = Checkbox("Ask first", isOn: false)
    checkbox.onChange = { changes.append($0) }
    #expect(checkbox.accessibilityPerformPress())
    #expect(checkbox.isOn)
    #expect(changes == [true])
}

@MainActor
@Test("A label in a spaced token style keeps the letter spacing through new text and colours")
func labelTracking() {
    func kern(_ label: TextLabel) -> CGFloat? {
        label.attributedStringValue.attribute(.kern, at: 0, effectiveRange: nil) as? CGFloat
    }
    let caps = DesignTokens.Text.labelCaps
    let label = TextLabel("CHANGED FILES", style: caps, color: Theme.Color.textMuted)
    #expect(abs((kern(label) ?? 0) - caps.size * caps.tracking) < 0.001)
    label.stringValue = "WORKSPACES"
    label.color = Theme.Color.textBody
    #expect(label.stringValue == "WORKSPACES")
    #expect(abs((kern(label) ?? 0) - caps.size * caps.tracking) < 0.001)
    let color = label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    #expect(color == Theme.Color.textBody.nsColor)

    // Text given with its own attributes keeps them.
    label.attributedStringValue = NSAttributedString(string: "MINE", attributes: [.font: caps.nsFont])
    label.color = Theme.Color.textMuted
    #expect(kern(label) == nil)

    let body = TextLabel("Body", style: DesignTokens.Text.body)
    #expect(kern(body) == nil)
    body.use(caps)
    #expect(abs((kern(body) ?? 0) - caps.size * caps.tracking) < 0.001)
    body.use(DesignTokens.Text.body)
    #expect(kern(body) == nil)
    #expect(body.stringValue == "Body")
}

@Test("Every icon parses to a path inside the 24-point grid")
func iconsParse() {
    for icon in Icon.allCases {
        let box = icon.path.boundingBoxOfPath
        #expect(!box.isEmpty || box.width > 0 || box.height > 0, "\(icon)")
        #expect(box.minX >= 0 && box.maxX <= 24 && box.minY >= 0 && box.maxY <= 24, "\(icon)")
    }
}

@Test("Statuses map to the dots of the design: red errors, yellow needs you, ring for idle")
func statusDots() {
    #expect(AgentStatus.working.dotStyle == .working)
    #expect(AgentStatus.needsYou.dotStyle == .waiting)
    #expect(AgentStatus.done.dotStyle == .done)
    #expect(AgentStatus.exited(code: 1).dotStyle == .error)
    #expect(AgentStatus.notFound.dotStyle == .error)
    #expect(AgentStatus.idle.dotStyle == .idle)
    #expect(AgentStatus.stopped.dotStyle == .idle)
}

@Test("A dialog over a dialog keeps one scrim, on the topmost; closing it moves the scrim back")
func oneScrim() {
    let host = OverlayHost(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let first = NSView()
    let second = NSView()
    // Catchers are the views the host adds under each dialog; the dimmed ones have a colour.
    func dimmed() -> [Int] {
        host.subviews.indices.filter { index in
            let view = host.subviews[index]
            guard view !== first, view !== second else { return false }
            view.updateLayer()
            return (view.layer?.backgroundColor?.alpha ?? 0) > 0
        }
    }
    host.present(first, scrim: true, dismissOnOutsideClick: nil)
    #expect(dimmed() == [0])
    host.present(second, scrim: true, dismissOnOutsideClick: nil)
    #expect(dimmed() == [2])
    host.dismiss(second)
    #expect(dimmed() == [0])
}

@MainActor
@Test("A dialog stays centred and fits the window as the window is resized")
func dialogFollowsResize() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    let host = try #require(OverlayHost.of(window))
    let dialog = DialogView(title: "Delete?", width: 400, body: TextDialogBody([]), hint: "", buttons: [])
    dialog.show(in: window)
    #expect(abs(dialog.frame.midX - host.bounds.midX) <= 1)
    window.setContentSize(NSSize(width: 300, height: 400))
    #expect(dialog.frame.width < 300)
    #expect(abs(dialog.frame.midX - host.bounds.midX) <= 1)
    #expect(abs(dialog.frame.midY - host.bounds.midY) <= 1)
}

@MainActor
@Test("A dialog taller than the window stays inside it; its body scrolls to a focused field")
func tallDialogScrollsBody() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 760, height: 420),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    let host = try #require(OverlayHost.of(window))
    let lines = (1...40).map { TextLabel("line \($0)", style: DesignTokens.Text.body, color: Theme.Color.textBody) }
    let field = NSTextField(string: "last")
    let dialog = DialogView(
        title: "Save changes?",
        width: 460,
        body: TextDialogBody(lines + [field], spacing: 0),
        hint: "",
        buttons: [ChromeButton("Save", style: .primary)]
    )
    dialog.show(in: window)
    dialog.layoutSubtreeIfNeeded()
    #expect(dialog.frame.height == host.bounds.height - 64)
    #expect(abs(dialog.frame.midY - host.bounds.midY) <= 1)
    let scroll = try #require(dialog.subviews.compactMap { $0 as? NSScrollView }.first)
    #expect(scroll.contentView.bounds.minY == 0)
    window.makeFirstResponder(field)
    let shown = scroll.contentView.bounds
    #expect(shown.contains(scroll.documentView?.convert(field.bounds, from: field) ?? .zero))
    #expect(shown.minY > 0)
}

/// A body that scrolls a list of its own, `needed` tall with all its rows and `shortest` with none.
@MainActor
private final class ListBody: NSView, DialogBody {
    let needed: CGFloat
    let shortest: CGFloat

    init(needed: CGFloat, shortest: CGFloat) {
        self.needed = needed
        self.shortest = shortest
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fitsShorterHeight: Bool { true }

    func height(forWidth width: CGFloat) -> CGFloat { needed }

    func shortestHeight(forWidth width: CGFloat) -> CGFloat { shortest }
}

@MainActor
@Test("A dialog with a list grows to half the window, never below its shortest body, and fits a short list")
func listDialogGrowsToHalfTheWindow() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    let host = try #require(OverlayHost.of(window))
    func cardHeight(needed: CGFloat, shortest: CGFloat) -> CGFloat {
        let dialog = DialogView(
            title: "Push",
            width: 760,
            body: ListBody(needed: needed, shortest: shortest),
            hint: "",
            buttons: [ChromeButton("Push", style: .primary)]
        )
        dialog.show(in: window)
        defer { dialog.close() }
        return dialog.frame.height
    }
    let chrome = cardHeight(needed: 0, shortest: 0)
    #expect(cardHeight(needed: 8000, shortest: 180) == host.bounds.height / 2)
    #expect(cardHeight(needed: 200, shortest: 180) == chrome + 200)
    window.setContentSize(NSSize(width: 760, height: 420))
    #expect(cardHeight(needed: 8000, shortest: 180) == chrome + 180)
    #expect(cardHeight(needed: 8000, shortest: 1000) == host.bounds.height - 64)
}

@MainActor
@Test("A dialog too short for its list's shortest body scrolls the body whole at that height")
func listDialogScrollsWholeBelowItsShortest() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 760, height: 420),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    func shown(shortest: CGFloat) -> (body: NSRect, scroll: NSScrollView?) {
        let body = ListBody(needed: 8000, shortest: shortest)
        let dialog = DialogView(
            title: "Merge into",
            width: 540,
            body: body,
            hint: "",
            buttons: [ChromeButton("Merge", style: .primary)]
        )
        dialog.show(in: window)
        defer { dialog.close() }
        return (body.frame, body.enclosingScrollView)
    }
    let tall = shown(shortest: 1000)
    let scroll = try #require(tall.scroll)
    #expect(tall.body.height == 1000)
    #expect(scroll.frame.height < 1000)
    let fits = shown(shortest: 100)
    let fitsScroll = try #require(fits.scroll)
    #expect(fits.body.height == fitsScroll.frame.height)
}

/// A tall body whose text view, at the bottom in a box of its own, has the body as its delegate, as the
/// Commit window's message does.
@MainActor
private final class MessageBody: NSView, DialogBody, NSTextViewDelegate {
    let box = NSScrollView()
    let text = NSTextView()

    init() {
        super.init(frame: .zero)
        box.documentView = text
        text.delegate = self
        addSubview(box)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func height(forWidth width: CGFloat) -> CGFloat { 900 }

    override func layout() {
        super.layout()
        box.frame = NSRect(x: 0, y: 800, width: bounds.width, height: 100)
        text.frame = box.contentView.bounds
    }
}

@MainActor
@Test("A dialog's body scrolls to a focused text view whose delegate is the body, not to the body's top")
func dialogScrollsToTextViewDelegatingToBody() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 760, height: 420),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: true
    )
    window.isReleasedWhenClosed = false
    let body = MessageBody()
    let dialog = DialogView(title: "Commit to", width: 460, body: body, hint: "", buttons: [])
    dialog.show(in: window)
    dialog.layoutSubtreeIfNeeded()
    window.makeFirstResponder(body.text)
    let scroll = try #require(dialog.subviews.compactMap { $0 as? NSScrollView }.first)
    let shown = scroll.contentView.bounds
    #expect(shown.contains(scroll.documentView?.convert(body.box.bounds, from: body.box) ?? .zero))
}

@MainActor
@Test("A menu search shows the matching rows in their groups and reuses the rows made for an earlier key")
func menuSearchReusesRows() throws {
    var group = MenuItem("Local")
    group.isCollapsible = true
    group.isCollapsed = true
    var entries: [MenuEntry] = [.item(group)]
    for name in ["feature/bots", "feature/billing", "fix/login"] {
        var item = MenuItem(name)
        item.indent = 16
        entries.append(.item(item))
    }
    let menu = PopupMenu(entries, width: 320, searchPlaceholder: "Search branches")
    let field = try #require(menu.subviews.compactMap { $0 as? NSTextField }.first)
    let list = try #require(menu.subviews.compactMap { $0 as? NSScrollView }.first?.documentView)
    func type(_ text: String) -> [NSView] {
        field.stringValue = text
        menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        return list.subviews.filter { !$0.isHidden }.sorted { $0.frame.minY < $1.frame.minY }
    }
    #expect(type("").count == 1)
    let feature = type("feat")
    #expect(feature.count == 3)
    let again = type("fea")
    #expect(again.map(ObjectIdentifier.init) == feature.map(ObjectIdentifier.init))
    #expect(type("login").count == 2)
    #expect(type("").count == 1)
}

@MainActor
@Test("A search-only row shows only while a search matches it")
func menuSearchOnlyRow() throws {
    var hidden = MenuItem("drakkar/agent-a1")
    hidden.isSearchOnly = true
    let menu = PopupMenu([.item(MenuItem("main")), .item(hidden)], width: 320, searchPlaceholder: "Search branches")
    let field = try #require(menu.subviews.compactMap { $0 as? NSTextField }.first)
    let list = try #require(menu.subviews.compactMap { $0 as? NSScrollView }.first?.documentView)
    func type(_ text: String) -> Int {
        field.stringValue = text
        menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        return list.subviews.count { !$0.isHidden }
    }
    #expect(type("") == 1)
    #expect(type("agent") == 1)
    #expect(type("main") == 1)
    #expect(type("a") == 2)
    #expect(type("") == 1)
}

@MainActor
@Test("A notice's link stays inside the card: after a short detail, under a long one that wraps")
func noticeLinkInside() throws {
    let width = Metrics.noticeWidth
    func arranged(_ detail: String) throws -> (link: NSRect, detail: NSRect) {
        let notice = NoticeView(
            dot: .waiting,
            title: "gopls is not installed",
            detail: detail,
            actionTitle: "Copy command"
        )
        notice.frame = NSRect(x: 0, y: 0, width: width, height: notice.fittingHeight(width: width))
        notice.layout()
        let buttons = notice.subviews.compactMap { $0 as? ChromeButton }
        let link = try #require(buttons.first { $0.title == "Copy command" })
        let label = try #require(notice.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == detail })
        #expect(link.frame.maxX <= width && link.frame.maxY <= notice.frame.height)
        #expect(label.frame.maxX <= width && label.frame.maxY <= notice.frame.height)
        return (link.frame, label.frame)
    }
    let short = try arranged("Install it with brew install gopls")
    #expect(short.link.minX > short.detail.maxX && short.link.minY < short.detail.maxY)
    let long = try arranged("It ships with Xcode. Install the command line tools with xcode-select --install")
    #expect(long.detail.height > short.detail.height)
    #expect(long.link.minY >= long.detail.maxY && long.link.minX < long.detail.minX + 4)
}

@MainActor
@Test("A detail of a line per project starts under the title and the card holds every line")
func noticeLinesUnderTitle() throws {
    let width = Metrics.noticeWidth
    let lines = "api · 1 file · a9bb8ba\nweb · 1 file · bbf8a2f"
    let notice = NoticeView(
        mark: .dot(.done),
        title: "Committed in 2 projects",
        detail: lines,
        links: [],
        detailLines: 2
    )
    let height = notice.fittingHeight(width: width)
    notice.frame = NSRect(x: 0, y: 0, width: width, height: height)
    notice.layout()
    let labels = notice.subviews.compactMap { $0 as? TextLabel }
    let title = try #require(labels.first { $0.stringValue.hasPrefix("Committed") })
    let detail = try #require(labels.first { $0.stringValue == lines })
    let one = NoticeView(mark: .dot(.done), title: "Committed", detail: "api · 1 file", links: [])
    #expect(detail.frame.minY >= title.frame.maxY - 4)
    #expect(detail.frame.maxY <= height)
    #expect(height > one.fittingHeight(width: width))
}

@MainActor
@Test("Show full output keeps its notice, so Undo is still there when the output closes")
func noticeLinkKeepsNotice() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    var shown = 0
    var undone = 0
    let notice = NoticeView(
        dot: .waiting,
        title: "Deleted ws-3 · teardown failed",
        detail: "docker compose down: exit 1",
        links: [
            NoticeLink("Show full output", closesNotice: false) { shown += 1 },
            NoticeLink("Undo") { undone += 1 },
        ]
    )
    notice.show(in: window)
    let buttons = notice.subviews.compactMap { $0 as? ChromeButton }
    let output = try #require(buttons.first { $0.title == "Show full output" })
    let undo = try #require(buttons.first { $0.title == "Undo" })
    output.onPress?()
    #expect(shown == 1 && notice.superview != nil)
    undo.onPress?()
    #expect(undone == 1 && notice.superview == nil)
}

@MainActor
@Test("A copied path is cut in the middle on its notice, keeping both ends")
func copyNoticeDetail() {
    #expect(CopyNotice.detail(for: "@src/") == "@src/ · paste with ⌘V")
    let measure: (String) -> CGFloat = { CGFloat($0.count) }
    let path = "/Users/me/Projects/shop/Billing/Cost.php"
    let fitted = CopyNotice.fit(path, room: 40, measure: measure)
    #expect(fitted.count <= 40 && fitted.hasSuffix(" · paste with ⌘V"))
    #expect(fitted.contains("…") && !fitted.contains("\n"))
    let tight = CopyNotice.fit(path, room: 20, measure: measure)
    #expect(tight.hasSuffix("\npaste with ⌘V") && !tight.contains("·") && tight.split(separator: "\n")[0].count <= 20)
    let long = "/Users/deno/Projects/drakkar/Sources/DrakkarUI/Components/CopyNotice.swift"
    let cut = CopyNotice.middleTruncated(long, limit: 20)
    #expect(cut.count == 20)
    #expect(cut.hasPrefix("/Users/de") && cut.hasSuffix("tice.swift") && cut.contains("…"))
}

@Test("A tab row keeps the whole pane count, then the bare number, then drops it")
func paneCountFit() {
    func fit(_ available: CGFloat) -> CountFit {
        CountFit.choose(available: available, name: 50, minName: 20, full: 60, short: 18)
    }
    #expect(fit(110) == .full)
    #expect(fit(100) == .short)
    #expect(fit(38) == .short)
    #expect(fit(37) == .hidden)
}

@Test("A narrow row drops its optional text before the name is cut")
func optionalTextFit() {
    #expect(OptionalTextFit.keeps(name: 80, others: 30, optional: 60, available: 170))
    #expect(!OptionalTextFit.keeps(name: 80, others: 30, optional: 60, available: 169))
    #expect(!OptionalTextFit.keeps(name: 80, others: 0, optional: 60, available: 100))
}

@Test("A flow notice title is measured: a usual one fits uncut, a wide one does not")
@MainActor
func noticeTitleFits() {
    #expect(NoticeView.titleFits("claude added a check · swift test"))
    #expect(NoticeView.titleFits("claude turned on a check · make lint"))
    #expect(!NoticeView.titleFits("claude added a check · " + String(repeating: "W", count: 30)))
}
