import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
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

@Test("Every icon parses to a path inside its grid")
func iconsParse() {
    for icon in Icon.allCases {
        let box = icon.path.boundingBoxOfPath
        let grid = icon.grid
        #expect(!box.isEmpty || box.width > 0 || box.height > 0, "\(icon)")
        #expect(box.minX >= 0 && box.maxX <= grid && box.minY >= 0 && box.maxY <= grid, "\(icon)")
    }
}

@Test("Every icon is stroked by one line on a 24-point square, whatever its grid; a filled one by none")
func iconsShareOneStroke() {
    for icon in Icon.allCases where icon != .magicWand {
        #expect(abs(icon.strokeWidth * 24 / icon.grid - 1.8) < 0.001, "\(icon)")
    }
    #expect(Icon.magicWand.strokeWidth == 0)
}

@Test("No two icons share a path: a screen takes the icon the set has")
func iconsDiffer() {
    let shared = Dictionary(grouping: Icon.allCases, by: \.pathData).values.filter { $0.count > 1 }
    #expect(
        shared.map { $0.map { "\($0)" }.sorted() } == [["currentBranch", "label"]],
        "only the tag of the current branch and a Backlog label are one shape under two meanings"
    )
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
    let window = OffscreenWindow(size: NSSize(width: 800, height: 600), styleMask: [.titled, .resizable])
    let host = try #require(OverlayHost.of(window))
    let dialog = DialogView(title: "Delete?", width: 400, body: TextDialogBody([]), hint: [], buttons: [])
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
    let window = OffscreenWindow(size: NSSize(width: 760, height: 420), styleMask: [.titled, .resizable])
    let host = try #require(OverlayHost.of(window))
    let lines = (1...40).map { TextLabel("line \($0)", style: DesignTokens.Text.body, color: Theme.Color.textBody) }
    let field = NSTextField(string: "last")
    let dialog = DialogView(
        title: "Save changes?",
        width: 460,
        body: TextDialogBody(lines + [field], spacing: 0),
        hint: [],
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
    let window = OffscreenWindow(size: NSSize(width: 1400, height: 900), styleMask: [.titled, .resizable])
    let host = try #require(OverlayHost.of(window))
    func cardHeight(needed: CGFloat, shortest: CGFloat) -> CGFloat {
        let dialog = DialogView(
            title: "Push",
            width: 760,
            body: ListBody(needed: needed, shortest: shortest),
            hint: [],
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
    let window = OffscreenWindow(size: NSSize(width: 760, height: 420), styleMask: [.titled, .resizable])
    func shown(shortest: CGFloat) -> (body: NSRect, scroll: NSScrollView?) {
        let body = ListBody(needed: 8000, shortest: shortest)
        let dialog = DialogView(
            title: "Merge into",
            width: 540,
            body: body,
            hint: [],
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
    let window = OffscreenWindow(size: NSSize(width: 760, height: 420), styleMask: [.titled, .resizable])
    let body = MessageBody()
    let dialog = DialogView(title: "Commit to", width: 460, body: body, hint: [], buttons: [])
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
    group.nesting.isCollapsible = true
    group.nesting.isCollapsed = true
    var entries: [MenuEntry] = [.item(group)]
    for name in ["feature/bots", "feature/billing", "fix/login"] {
        var item = MenuItem(name)
        item.nesting.indent = 16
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
    hidden.search.isOnlyFound = true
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

@Test("A copied file goes on the pasteboard as a file and as its path; a file not on disk only as its path")
@MainActor
func copiedFile() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "copy-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "notes one.md")
    try Data("x".utf8).write(to: file)
    let path = file.path(percentEncoded: false)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    CopyNotice.copy(path, as: .path, in: nil, file: file, pasteboard: pasteboard)
    #expect(pasteboard.string(forType: .string) == path)
    let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    #expect(urls?.map { $0.path(percentEncoded: false) } == [path])
    let field = NSTextView()
    field.isRichText = false
    field.readSelection(from: pasteboard)
    #expect(field.string == path)

    let gone = folder.appending(path: "gone.md")
    CopyNotice.copy(gone.path(percentEncoded: false), as: .path, in: nil, file: gone, pasteboard: pasteboard)
    #expect(pasteboard.string(forType: .string) == gone.path(percentEncoded: false))
    #expect(pasteboard.types?.contains(.fileURL) == false)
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

@Test("A tab row gives way: the bar, the background work, the share, the name; 2 panes is never bare beside the work")
func tabRowFit() {
    func fit(
        _ available: CGFloat,
        name: CGFloat = 50,
        meter: CGFloat = 0,
        share: CGFloat = 0,
        background: CGFloat = 0,
        panes: (CGFloat, CGFloat) = (0, 0)
    ) -> TabRowFit {
        TabRowFit.choose(
            available: available,
            TabRowFit.Widths(
                name: name,
                minName: 20,
                meter: meter,
                meterShare: share,
                background: background,
                panesFull: panes.0,
                panesShort: panes.1
            )
        )
    }
    func expected(meter: MeterFit = .hidden, background: Bool = false, panes: CountFit = .hidden) -> TabRowFit {
        TabRowFit(meter: meter, showsBackground: background, panes: panes)
    }
    // All of it fits: the bar stays. It goes once the name would be cut, the share goes under three letters.
    #expect(fit(110, meter: 60, share: 30) == expected(meter: .whole))
    #expect(fit(109, meter: 60, share: 30) == expected(meter: .share))
    #expect(fit(50, meter: 60, share: 30) == expected(meter: .share))
    #expect(fit(49, meter: 60, share: 30) == expected())
    // A name cut with or without the bar keeps it, until the bar leaves it under three letters.
    #expect(fit(80, name: 200, meter: 60, share: 30) == expected(meter: .whole))
    #expect(fit(79, name: 200, meter: 60, share: 30) == expected(meter: .share))
    // The background work takes the bar's place while the whole name fits, then goes before the share.
    #expect(fit(170, meter: 60, share: 30, background: 60) == expected(meter: .whole, background: true))
    #expect(fit(169, meter: 60, share: 30, background: 60) == expected(meter: .share, background: true))
    #expect(fit(140, meter: 60, share: 30, background: 60) == expected(meter: .share, background: true))
    // Without room for the work even so, the bar has no reason to go while the name stays whole.
    #expect(fit(139, meter: 60, share: 30, background: 60) == expected(meter: .whole))
    // 2 panes takes the bar's place too; a bare 2 does not, unless the name comes whole with it.
    #expect(fit(170, meter: 60, share: 30, panes: (60, 18)) == expected(meter: .whole, panes: .full))
    #expect(fit(169, meter: 60, share: 30, panes: (60, 18)) == expected(meter: .share, panes: .full))
    #expect(fit(100, meter: 60, share: 30, panes: (60, 18)) == expected(meter: .share, panes: .short))
    #expect(fit(80, name: 200, meter: 60, share: 30, panes: (60, 18)) == expected(meter: .whole))
    // With the share gone, nothing else stays either.
    #expect(fit(49, meter: 60, share: 30, background: 60, panes: (60, 18)) == expected())
    // Beside the work `2 panes` stays whole or goes first; the work going leaves it room.
    #expect(fit(170, background: 60, panes: (60, 18)) == expected(background: true, panes: .full))
    #expect(fit(169, background: 60, panes: (60, 18)) == expected(background: true))
    #expect(fit(110, background: 60, panes: (60, 18)) == expected(background: true))
    #expect(fit(100, background: 70, panes: (40, 18)) == expected(panes: .full))
    // Without the work the count may be cut down to a bare number.
    #expect(fit(100, panes: (60, 18)) == expected(panes: .short))
    #expect(fit(37, panes: (60, 18)) == expected())
}

@Test("A tab row keeps the status's time while the name keeps three letters beside it")
func statusTimeFit() {
    #expect(TabRowFit.showsStatusTime(room: 100, time: 30, name: 80, minName: 20))
    #expect(TabRowFit.showsStatusTime(room: 50, time: 30, name: 80, minName: 20))
    #expect(!TabRowFit.showsStatusTime(room: 49, time: 30, name: 80, minName: 20))
    // A name shorter than three letters needs only its own width.
    #expect(TabRowFit.showsStatusTime(room: 40, time: 30, name: 10, minName: 20))
}

@Test("A narrow row drops its optional text before the name is cut")
func optionalTextFit() {
    #expect(OptionalTextFit.keeps(name: 80, others: 30, optional: 60, available: 170))
    #expect(!OptionalTextFit.keeps(name: 80, others: 30, optional: 60, available: 169))
    #expect(!OptionalTextFit.keeps(name: 80, others: 0, optional: 60, available: 100))
}

@MainActor
@Suite("Notice view")
struct NoticeViewTests {
    private let width = Metrics.noticeWidth

    /// `face` laid out at the stack's width, or at `width` for a history row.
    private func laidOut(_ face: NoticeFace, style: NoticeView.Style = .stack) -> NoticeView {
        let notice = NoticeView(face, style: style)
        notice.frame = NSRect(x: 0, y: 0, width: width, height: notice.fittingHeight(width: width))
        notice.layout()
        return notice
    }

    private func label(_ text: String, in notice: NoticeView) throws -> TextLabel {
        try #require(notice.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == text })
    }

    private func link(_ title: String, in notice: NoticeView) throws -> ChromeButton {
        try #require(notice.subviews.compactMap { $0 as? ChromeButton }.first { $0.title == title })
    }

    private func shows(_ text: String, in notice: NoticeView) -> Bool {
        notice.subviews.contains { ($0 as? TextLabel)?.stringValue == text || ($0 as? ChromeButton)?.title == text }
    }

    private func face(text: String?, links: [String] = []) -> NoticeFace {
        var face = NoticeFace(mark: .dot(.waiting), title: "gopls is not installed", text: text)
        face.links = links.map { .link(NoticeAction($0, role: .open) {}) }
        return face
    }

    @Test("The links go on a row of their own under the text, from its left edge, inside the card")
    func linksUnderText() throws {
        let texts = [
            "Install it with brew install gopls",
            "It ships with Xcode. Install the command line tools with xcode-select --install",
        ]
        for text in texts {
            let notice = laidOut(face(text: text, links: ["Install in terminal", "Copy command"]))
            let shown = try label(text, in: notice)
            let first = try link("Install in terminal", in: notice)
            let second = try link("Copy command", in: notice)
            #expect(first.frame.minY >= shown.frame.maxY - 1)
            #expect(abs(first.frame.minX - shown.frame.minX) <= 4)
            #expect(second.frame.minX > first.frame.maxX && second.frame.minY == first.frame.minY)
            #expect(second.frame.maxX <= width && second.frame.maxY <= notice.frame.height)
        }
    }

    @Test("Without links there is no row for them: a notice with one line of text is 64 tall, a title alone 42")
    func noRowWithoutLinks() {
        #expect(laidOut(face(text: "Install it with brew install gopls")).frame.height == 64)
        #expect(laidOut(face(text: nil)).frame.height == 42)
        #expect(laidOut(face(text: "Install it with brew install gopls", links: ["Copy command"])).frame.height > 64)
    }

    @Test("The place leads the text: the project and the tab, then what it tells, in the stack and the history")
    func placeLeadsText() throws {
        var face = face(text: "swift test --filter Notice")
        face.project = "drakkar"
        face.tab = "fix-reattach"
        let notice = laidOut(face)
        _ = try label("drakkar · fix-reattach · swift test --filter Notice", in: notice)
        let row = laidOut(face, style: .historyRow(time: "3m", isMissed: false, isPinned: false))
        _ = try label("drakkar · fix-reattach · swift test --filter Notice", in: row)
    }

    @Test("A text of a line per project starts under the title and the card holds every line")
    func linesUnderTitle() throws {
        let lines = "api · 1 file · a9bb8ba\nweb · 1 file · bbf8a2f\ncli · 2 files · 0c1d2e3\ndocs · 1 file · 4f5a6b7"
        var many = NoticeFace(mark: .dot(.done), title: "Committed in 4 projects", text: lines)
        many.textLines = 4
        let notice = laidOut(many)
        let title = try label("Committed in 4 projects", in: notice)
        let text = try label(lines, in: notice)
        #expect(text.frame.minY >= title.frame.maxY - 4)
        #expect(text.frame.maxY <= notice.frame.height)
        #expect(text.frame.height >= text.fittingHeight(width: .greatestFiniteMagnitude) - 1)
    }

    @Test("Red lines go under the text and above the links, every one of them shown")
    func alertUncut() throws {
        let failures = (1...5).map { "wf-\($0): a branch named 'wf-\($0)' already exists" }.joined(separator: "\n")
        var face = NoticeFace(mark: .dot(.waiting), title: "Deleted 2 branches", text: "All were merged.")
        face.alert = failures
        face.links = [.link(NoticeAction("Undo", role: .undo) {})]
        let notice = laidOut(face)
        let text = try label("All were merged.", in: notice)
        let alert = try label(failures, in: notice)
        let undo = try link("Undo", in: notice)
        #expect(alert.frame.minY >= text.frame.maxY - 1 && undo.frame.minY >= alert.frame.maxY - 1)
        #expect(alert.frame.height >= alert.fittingHeight(width: alert.frame.width) - 1)
        #expect(alert.stringValue.split(separator: "\n").count == 5)
    }

    @Test("×N follows the title; one event shows no count")
    func countAfterTitle() throws {
        var face = NoticeFace(mark: .agent(.claude), title: "Tasks added", text: "Bell button, History popover")
        face.count = 5
        let notice = laidOut(face)
        let count = try label("×5", in: notice)
        #expect(count.frame.minX > (try label("Tasks added", in: notice)).frame.maxX)
        face.count = 1
        #expect(!shows("×1", in: laidOut(face)))
    }

    @Test("× says Dismiss and closes; a history row has none and shows its time instead")
    func dismissAndTime() throws {
        let notice = laidOut(face(text: "x"))
        var closed = 0
        notice.onClose = { closed += 1 }
        let close = try #require(notice.subviews.compactMap { $0 as? ChromeButton }.first { $0.toolTip == "Dismiss" })
        close.onPress?()
        #expect(closed == 1)
        let row = laidOut(face(text: "x"), style: .historyRow(time: "3m", isMissed: true, isPinned: false))
        let time = try label("3m", in: row)
        #expect(time.frame.maxX <= width && !time.isHidden)
        #expect(row.subviews.compactMap { $0 as? ChromeButton }.first { $0.toolTip == "Dismiss" }?.isHidden != false)
    }

    @Test("The hand shows over a notice whose click does something, in the stack and the history, and only then")
    func handWhenClickable() {
        let row = NoticeView.Style.historyRow(time: "3m", isMissed: false, isPinned: false)
        var clickable = face(text: "x")
        clickable.onClick = {}
        #expect(laidOut(clickable).showsPointingHand)
        #expect(laidOut(clickable, style: row).showsPointingHand)
        #expect(!laidOut(face(text: "x")).showsPointingHand)
        #expect(!laidOut(face(text: "x"), style: row).showsPointingHand)
        let notice = laidOut(face(text: "x"))
        notice.update(clickable)
        #expect(notice.showsPointingHand)
        notice.update(face(text: "x"))
        #expect(!notice.showsPointingHand)
    }

    @Test("A history row shows the time Undo has left after it, and Undone in its place once it ran")
    func undoTimeLeft() throws {
        var face = NoticeFace(mark: .dot(.done), title: "Deleted collect.sh", text: "Moved to the Trash.")
        face.links = [.link(NoticeAction("Undo", role: .undo) {}, timeLeft: "1:52")]
        let row = laidOut(face, style: .historyRow(time: "1m", isMissed: false, isPinned: false))
        let undo = try link("Undo", in: row)
        let left = try label("1:52", in: row)
        #expect(left.frame.minX >= undo.frame.maxX && abs(left.frame.midY - undo.frame.midY) <= 2)
        face.links = [.note("Undone")]
        let undone = laidOut(face, style: .historyRow(time: "1m", isMissed: false, isPinned: false))
        _ = try label("Undone", in: undone)
        #expect(!shows("Undo", in: undone))
    }

    @Test("A face that looks the same keeps the view's links but runs the newest closures")
    func updateKeepsLook() throws {
        var runs: [String] = []
        var face = face(text: "x")
        face.links = [.link(NoticeAction("Show", role: .open) { runs.append("old") })]
        let notice = laidOut(face)
        let before = try link("Show", in: notice)
        face.links = [.link(NoticeAction("Show", role: .open) { runs.append("new") })]
        notice.update(face)
        let after = try link("Show", in: notice)
        #expect(before === after)
        after.onPress?()
        #expect(runs == ["new"])
    }

    @Test("A flow notice title is measured: a usual one fits uncut, a wide one does not")
    func titleFits() {
        #expect(NoticeView.titleFits("claude added a check · swift test"))
        #expect(NoticeView.titleFits("claude turned on a check · make lint"))
        #expect(!NoticeView.titleFits("claude added a check · " + String(repeating: "W", count: 30)))
    }

    @Test("Allow goes when ×N, the server's label or a history row's time cut the title it approves")
    func allowNeedsWholeTitle() throws {
        var title = "claude added a check · "
        for letter in ["m", "i"] {
            while NoticeView.titleFits(title + letter) { title += letter }
        }
        #expect(NoticeView.titleFits(title))
        var face = NoticeFace(mark: .agent(.defaultAgent), title: title)
        var allow = NoticeAction("Allow", role: .change) {}
        allow.needsWholeTitle = true
        face.links = [.link(allow), .link(NoticeAction("Show", role: .open) {})]
        let row = NoticeView.Style.historyRow(time: "yesterday", isMissed: false, isPinned: false)

        let whole = laidOut(face)
        #expect(try !link("Allow", in: whole).isHidden)
        var joined = face
        joined.count = 2
        let counted = laidOut(joined)
        #expect(try link("Allow", in: counted).isHidden)
        #expect(try !link("Show", in: counted).isHidden)
        var remote = face
        remote.machine = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        #expect(try link("Allow", in: laidOut(remote)).isHidden)
        #expect(try link("Allow", in: laidOut(face, style: row)).isHidden)
    }

    @Test("Notices lie under a menu shown before them, and under one shown after them")
    func underMenus() throws {
        let window = OffscreenWindow(size: NSSize(width: 800, height: 600))
        let host = try #require(OverlayHost.of(window))
        let menu = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        host.present(menu, scrim: false, dismissOnOutsideClick: {})
        let notice = laidOut(face(text: "x"))
        host.showNotices([notice])
        let index = { (view: NSView) in host.subviews.firstIndex { $0 === view } ?? -1 }
        #expect(index(notice) < index(menu))
        host.dismiss(menu)
        host.present(menu, scrim: false, dismissOnOutsideClick: {})
        #expect(index(notice) < index(menu))
        #expect(notice.frame.maxX == host.bounds.width - Metrics.noticeInset)
    }
}
