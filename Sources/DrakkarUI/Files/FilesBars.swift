import AppKit
import DrakkarCore
import DrakkarState

// MARK: - File tabs

/// The row of file tabs: name, the copy it belongs to, a close button; the active one lit.
///
/// Tabs keep their width; when they do not fit the row scrolls and a ▾ after it lists them all.
final class FileTabStrip: FlippedView {
    private let store: FilesStore
    private let background = TabStripBackground()
    private var tabs: [FileTabView] = []
    private let scroller = TabScroller()
    private let overflowLine = Surface(background: Theme.Color.borderDivider)
    private let overflowButton = TabOverflowButton()
    private var reveal = RevealTrigger<UUID>()
    private var loop: ObservationLoop?

    init(store: FilesStore) {
        self.store = store
        super.init(frame: .zero)
        overflowButton.toolTip = "All open files"
        overflowButton.onPress = { [weak self] in self?.showAllFilesMenu() }
        [background, scroller, overflowLine, overflowButton].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        let documents = store.tabs
        if tabs.map(\.document.id) != documents.map(\.id) {
            tabs.forEach { $0.removeFromSuperview() }
            tabs = documents.map { document in
                let tab = FileTabView(document: document)
                tab.onPick = { [weak store] in store?.activate(document) }
                tab.onClose = { [weak store] in store?.closeTab(document) }
                scroller.addSubview(tab)
                return tab
            }
        }
        for tab in tabs {
            tab.isActive = tab.document.id == store.activeID
            tab.copyName = store.name(of: tab.document.copy)
        }
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        background.frame = bounds
        // The bottom divider is not part of the row.
        let height = bounds.height - 1
        var x: CGFloat = 0
        for tab in tabs {
            let width = ceil(tab.fittingWidth)
            tab.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
        }
        let fits = x <= bounds.width
        let cluster = 1 + TabOverflowMetrics.leadingPadding * 2 + TabOverflowButton.width(withDot: false)
        let viewport = fits ? bounds.width : max(0, bounds.width - cluster)
        let active = tabs.first { $0.document.id == store.activeID }.map { $0.frame.minX...$0.frame.maxX }
        var offset = StripScroll.clamp(scroller.offset, content: x, viewport: viewport)
        if reveal.isDue(id: store.activeID, span: active, room: bounds.width), viewport > 0 {
            reveal.done(id: store.activeID, span: active, room: bounds.width)
            if let active { offset = StripScroll.revealing(active, offset: offset, viewport: viewport) }
        }
        scroller.place(NSRect(x: 0, y: 0, width: viewport, height: bounds.height), content: x, offset: offset)
        overflowLine.isHidden = fits
        overflowButton.isHidden = fits
        if !fits {
            overflowLine.frame = NSRect(x: scroller.frame.maxX, y: 0, width: 1, height: height)
            overflowButton.frame = NSRect(
                x: scroller.frame.maxX + 1 + TabOverflowMetrics.leadingPadding,
                y: (height - FilesMetrics.overflowButtonHeight) / 2,
                width: TabOverflowButton.width(withDot: false),
                height: FilesMetrics.overflowButtonHeight
            )
        }
    }

    /// The ▾ of a row that scrolls: every open file in tab order, the active one highlighted; 1–9
    /// pick the first nine while it is open.
    private func showAllFilesMenu() {
        guard let window else { return }
        let documents = store.tabs
        var entries: [MenuEntry] = [.header("OPEN FILES", trailing: "\(documents.count)")]
        for (index, document) in documents.enumerated() {
            let key = index < 9 ? String(index + 1) : nil
            var item = MenuItem(document.name, key: key) { [weak self, weak store, weak document] in
                guard let store, let document else { return }
                store.activate(document)
                // ↵ right away picks the active file, which the wheel may have taken out of sight.
                self?.reveal.reset()
                self?.needsLayout = true
            }
            let content = FileIconContent(fileName: document.name)
            item.makeLeading = {
                FileIconView(content, outlineSize: FilesMetrics.tabIcon, outlineColor: Theme.Color.textBody)
            }
            let dirty = FileTabView.dirtyDot(of: document)
            item.titleDot = dirty == .hidden ? nil : dirty
            item.detail = store.name(of: document.copy)
            item.monoDetail = true
            item.accessKey = key?.first
            item.isCurrent = document.id == store.activeID
            entries.append(.item(item))
        }
        overflowButton.isOn = true
        let anchor = overflowButton.convert(overflowButton.bounds, to: nil)
        PopupMenu(entries, width: Metrics.allFilesMenuWidth)
            .show(in: window, anchor: anchor, placement: .belowTrailing) { [weak self] in
                self?.overflowButton.isOn = false
            }
    }
}

/// The strip's background with its bottom divider.
private final class TabStripBackground: Surface {
    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// One file tab.
private final class FileTabView: Surface {
    let document: EditorDocument
    var onPick: (() -> Void)?
    var onClose: (() -> Void)?
    var isActive = false {
        didSet {
            background = isActive ? Theme.Color.surfaceTerminal : nil
            accentLine.isHidden = !isActive
            name.color = isActive ? Theme.Color.textPrimary : Theme.Color.textBody
            icon.outlineColor = name.color
        }
    }
    var copyName = "" {
        didSet {
            copy.stringValue = copyName
            toolTip = "\(copyName) · \(document.path)"
        }
    }
    private let icon = FileIconView(outlineSize: FilesMetrics.tabIcon, outlineColor: Theme.Color.textBody)
    private let name = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody)
    private let copy = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let dirty = StatusDotView(.hidden, diameter: Metrics.dotSmall)
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private let accentLine = Surface(background: Theme.Color.accent)
    private var loop: ObservationLoop?

    init(document: EditorDocument) {
        self.document = document
        super.init()
        dividers = [.right]
        close.iconSize = FilesMetrics.tabCloseIcon
        showsPointingHand = true
        close.toolTip = "Close (⌘W)"
        close.onPress = { [weak self] in self?.onClose?() }
        [icon, name, copy, dirty, close, accentLine].forEach(addSubview)
        accentLine.isHidden = true
        loop = ObservationLoop { [weak self] in
            guard let self else { return }
            self.name.stringValue = document.name
            self.icon.content = FileIconContent(fileName: document.name)
            self.dirty.style = Self.dirtyDot(of: document)
            self.needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The dot of a file: yellow while the disk changed under its edits, a ring while not saved.
    static func dirtyDot(of document: EditorDocument) -> DotStyle {
        document.conflict != nil ? .waiting : (document.isDirty ? .idle : .hidden)
    }

    var fittingWidth: CGFloat {
        typealias Dims = FilesMetrics
        return Dims.tabLeftPadding + FileIcon.slot + Dims.tabGap + name.fittingWidth + DesignTokens.Space.s6
            + copy.fittingWidth + DesignTokens.Space.s6 + Dims.tabClose + Dims.tabRightPadding
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        accentLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.activeTabLine)
        var x = Dims.tabLeftPadding
        icon.frame = NSRect(x: x, y: (height - FileIcon.slot) / 2, width: FileIcon.slot, height: FileIcon.slot)
        x += FileIcon.slot + Dims.tabGap
        let closeX = bounds.width - Dims.tabRightPadding - Dims.tabClose
        close.frame = NSRect(x: closeX, y: (height - Dims.tabClose) / 2, width: Dims.tabClose, height: Dims.tabClose)
        let nameWidth = min(name.fittingWidth, max(0, closeX - x - DesignTokens.Space.s6))
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s6 - DesignTokens.Space.s4
        let copyWidth = min(copy.fittingWidth, max(0, closeX - x - DesignTokens.Space.s6))
        place(copy, x: x, height: height, width: copyWidth)
        let dotSize = Metrics.dotSmall
        dirty.frame = NSRect(
            x: closeX - dotSize - DesignTokens.Space.s2,
            y: (height - dotSize) / 2,
            width: dotSize,
            height: dotSize
        )
    }

    override package func mouseDown(with event: NSEvent) {
        onPick?()
    }

    override package func otherMouseUp(with event: NSEvent) {
        // A middle click closes the tab, as in browsers.
        onClose?()
    }
}

// MARK: - Banner

/// Calls `tick` every 5 seconds while it runs, so that "10 s ago" in a bar stays true.
final class AgeClock {
    private let tick: () -> Void
    private var task: Task<Void, Never>?

    init(_ tick: @escaping () -> Void) {
        self.tick = tick
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                self.tick()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// The yellow bar when the agent changed the file under unsaved edits: three ways out.
package final class ConflictBanner: Surface {
    var onShowDifference: (() -> Void)?
    var onTakeTheirs: (() -> Void)?
    var onKeepMine: (() -> Void)?
    var onClose: (() -> Void)?
    private let star = TextLabel("✻", style: DesignTokens.Text.body, color: Theme.Color.accent)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let show = ChromeButton("Show difference", style: .secondary)
    private let take = ChromeButton("Take claude's", style: .secondary)
    private let keep = ChromeButton("Keep mine", style: .secondary)
    private let close = ChromeButton("Close tab", style: .secondary)
    private var conflict: ExternalChange?
    private lazy var clock = AgeClock { [weak self] in self?.updateMessage() }

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        show.toolTip = "Compare your version with the one on disk and choose per difference"
        close.toolTip = "Close the tab without writing your edits"
        for button in [show, take, keep, close] {
            button.textFont = DesignTokens.Text.small.nsFont
            button.textColor = Theme.Color.textPrimary
        }
        show.onPress = { [weak self] in self?.onShowDifference?() }
        take.onPress = { [weak self] in self?.onTakeTheirs?() }
        keep.onPress = { [weak self] in self?.onKeepMine?() }
        close.onPress = { [weak self] in self?.onClose?() }
        [star, message, show, take, keep, close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isHidden: Bool {
        didSet { if isHidden { clock.stop() } }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clock.stop() }
    }

    func show(_ conflict: ExternalChange) {
        self.conflict = conflict
        let gone = conflict.kind.isGone
        show.isHidden = gone
        take.isHidden = gone
        close.isHidden = !gone
        keep.isHidden = !conflict.canKeepMine
        take.title = conflict.agent.map { "Take \($0)'s" } ?? "Take the disk version"
        take.toolTip = "Drop your unsaved edits and load \(conflict.agent.map { "\($0)'s" } ?? "the") version"
        keep.toolTip =
            conflict.kind == .deleted
            ? "Write your version back to disk" : "Save your version over the one on disk"
        star.isHidden = conflict.agent == nil
        updateMessage()
        clock.start()
        needsLayout = true
    }

    /// The first sentence: who changed the file and when.
    static func sentence(conflict: ExternalChange?, now: Date = .now) -> String {
        guard let conflict else { return "" }
        let ago = age(of: conflict.date, now: now)
        switch conflict.kind {
        case .changed:
            if let agent = conflict.agent { return "\(agent) changed this file \(ago), while you were editing it." }
            return "This file changed on disk \(ago), while you were editing it."
        case .deleted:
            if let agent = conflict.agent {
                return "\(agent) deleted or moved this file \(ago). Your text is only in this tab."
            }
            return "This file was deleted or moved \(ago). Your text is only in this tab."
        case .unreadable(let reason):
            return "\(reason) now (\(ago)). Your text is only in this tab."
        }
    }

    static func age(of date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(max(1, seconds / 5 * 5)) s ago" }
        if seconds < 3600 { return "\(seconds / 60) min ago" }
        return "\(seconds / 3600) h ago"
    }

    private func updateMessage() {
        let ending = conflict?.kind.isGone == true ? "" : " Choose which version to keep."
        message.stringValue = Self.sentence(conflict: conflict) + ending
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var right = bounds.width - Dims.barPadding
        for button in [close, keep, take, show] where !button.isHidden {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(
                x: right - width,
                y: (height - Dims.bannerButtonHeight) / 2,
                width: width,
                height: Dims.bannerButtonHeight
            )
            right -= width + Dims.barGap
        }
        var x = Dims.barPadding
        if !star.isHidden {
            let width = star.fittingWidth
            place(star, x: x, height: height, width: width)
            x += width + Dims.barGap - DesignTokens.Space.s4
        }
        place(message, x: x, height: height, width: max(0, right - x))
    }
}

/// The red bar when a save failed: the reason and Try again; ⌘S does the same.
///
/// Autosave makes saving invisible, so a failure must not be: the text exists only in the tab.
package final class SaveFailedBanner: Surface {
    var onTryAgain: (() -> Void)?
    private let icon = AlertIcon()
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let tryAgain = ChromeButton("Try again", style: .secondary)

    init() {
        super.init(background: Theme.Color.statusError.opacity(FilesMetrics.failedBannerOpacity))
        dividers = [.bottom]
        dividerColor = Theme.Color.statusError
        tryAgain.keyHint = "⌘S"
        tryAgain.textFont = DesignTokens.Text.small.nsFont
        tryAgain.textColor = Theme.Color.textPrimary
        tryAgain.toolTip = "Write the file again"
        tryAgain.onPress = { [weak self] in self?.onTryAgain?() }
        [icon, message, tryAgain].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(name: String, reason: String) {
        message.stringValue = Self.sentence(name: name, reason: reason)
        message.toolTip = message.stringValue
        needsLayout = true
    }

    /// Builds the banner's text.
    ///
    /// `Couldn’t save conn.py: permission denied. Your edits are only in this tab.`
    static func sentence(name: String, reason: String) -> String {
        let trimmed = reason.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return "Couldn’t save \(name): \(trimmed). Your edits are only in this tab."
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var right = bounds.width - Dims.barPadding
        let width = tryAgain.intrinsicContentSize.width
        tryAgain.frame = NSRect(
            x: right - width,
            y: (height - Dims.bannerButtonHeight) / 2,
            width: width,
            height: Dims.bannerButtonHeight
        )
        right -= width + Dims.barGap
        let iconSize = Dims.bannerIcon
        icon.frame = NSRect(x: Dims.barPadding, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        let x = icon.frame.maxX + Dims.barGap - DesignTokens.Space.s2
        place(message, x: x, height: height, width: max(0, right - x))
    }
}

/// The yellow bar that asks once per project whether its language servers may start
/// (`EditorStates.dc.html`, B166, picture 1): a server can run the repository's code.
final class ServerPermissionBar: Surface {
    var onStart: (() -> Void)?
    var onNotNow: (() -> Void)?
    private let icon = PathIcon(PathIcon.warning, size: FilesMetrics.bannerIcon, color: Theme.Color.statusWaiting)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary).wraps(lines: 2)
    private let start = ChromeButton("Start", style: .secondary)
    private let notNow = ChromeButton("Not now", style: .secondary)

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        start.toolTip = "Start the language servers in every copy of this project, now and after a relaunch"
        notNow.toolTip = "Keep them off until Drakkar starts again; a click on “off” in the status bar starts them"
        for button in [start, notNow] {
            button.textFont = DesignTokens.Text.small.nsFont
            button.textColor = Theme.Color.textPrimary
        }
        start.onPress = { [weak self] in self?.onStart?() }
        notNow.onPress = { [weak self] in self?.onNotNow?() }
        [icon, message, start, notNow].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(project: String) {
        message.stringValue = Self.sentence(project: project)
        message.toolTip = message.stringValue
        needsLayout = true
    }

    /// Builds the question.
    static func sentence(project: String) -> String {
        "Language servers can run code from \(project): build scripts, plugins named in its config. "
            + "Start them for this project?"
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var right = bounds.width - Dims.barPadding
        for button in [notNow, start] {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(
                x: right - width,
                y: (height - Dims.bannerButtonHeight) / 2,
                width: width,
                height: Dims.bannerButtonHeight
            )
            right -= width + Dims.barGap
        }
        let iconSize = Dims.bannerIcon
        icon.frame = NSRect(x: Dims.barPadding, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        let x = icon.frame.maxX + Dims.barGap
        let width = max(0, right - x)
        // The question wraps onto a second line in a narrow window, centred like a one-line message.
        let textHeight = min(height, message.fittingHeight(width: width))
        message.frame = NSRect(x: x, y: ((height - textHeight) / 2).rounded(), width: width, height: textHeight)
    }
}

/// The circled `!` of the failed-save banner, stroked in the error colour.
private final class AlertIcon: FlippedView {
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = min(bounds.width, bounds.height)
        context.saveGState()
        context.translateBy(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2)
        context.scaleBy(x: size / 24, y: size / 24)
        context.addPath(SVGPath.path(FilesIcon.alert))
        context.setStrokeColor(Theme.Color.statusError.nsColor.cgColor)
        context.setLineWidth(2)
        context.setLineCap(.round)
        context.strokePath()
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Comparison toolbar

/// The same yellow bar while comparing: one chip per difference, ↑ ↓, Cancel, Apply.
package final class MergeToolbar: Surface {
    var onFocus: ((Int) -> Void)?
    var onMove: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    var onApply: (() -> Void)?
    private let star = TextLabel("✻", style: DesignTokens.Text.body, color: Theme.Color.accent)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let count = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private var chips: [MergeChip] = []
    private let up = PathButton(path: FilesIcon.arrowUp, iconSize: FilesMetrics.treeIcon)
    private let down = PathButton(path: FilesIcon.arrowDown, iconSize: FilesMetrics.treeIcon)
    private let separator = Surface(background: Theme.Color.borderControl)
    private let cancel = ChromeButton("Cancel", style: .secondary)
    private let apply = ChromeButton("Apply", style: .primary)
    private var conflict: ExternalChange?
    private lazy var clock = AgeClock { [weak self] in self?.updateMessage() }

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        up.toolTip = "Previous difference (⇧F7)"
        down.toolTip = "Next difference (F7)"
        up.onPress = { [weak self] in self?.onMove?(-1) }
        down.onPress = { [weak self] in self?.onMove?(1) }
        cancel.keyHint = "Esc"
        cancel.textFont = DesignTokens.Text.small.nsFont
        cancel.textColor = Theme.Color.textPrimary
        cancel.toolTip = "Close the comparison and go back to editing; nothing is saved"
        cancel.onPress = { [weak self] in self?.onCancel?() }
        apply.keyHint = "⌘S"
        apply.textFont = DesignTokens.Text.small.nsFont
        apply.onPress = { [weak self] in self?.onApply?() }
        [star, message, count, up, down, separator, cancel, apply].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isHidden: Bool {
        didSet { if isHidden { clock.stop() } }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clock.stop() }
    }

    /// Shows a comparison; `conflict` is the change on disk it compares with, which the message names.
    func show(_ session: MergeSession, conflict: ExternalChange?) {
        star.isHidden = session.agent == nil
        self.conflict = conflict
        updateMessage()
        clock.start()
        let total = session.choices.count
        count.stringValue = total == 1 ? "1 difference" : "\(total) differences"
        // Chips group like the board: the chosen ones by side, then the ones still open.
        chips.forEach { $0.removeFromSuperview() }
        chips = []
        let theirsName = session.agent.map { "\($0)'s" } ?? "disk"
        let groups: [(word: String, side: ThreeWayMerge.Side?)] = [
            ("mine", .mine), (theirsName, .theirs), ("not chosen", nil),
        ]
        for (word, side) in groups {
            let indices = session.choices.indices.filter { session.choices[$0] == side }
            guard !indices.isEmpty else { continue }
            let chip = MergeChip(count: indices.count, word: word, open: side == nil)
            chip.isCurrent = indices.contains(session.current)
            chip.toolTip = "Differences " + indices.map { "\($0 + 1)" }.joined(separator: ", ")
            let first = indices.first { $0 != session.current } ?? indices[0]
            chip.onPress = { [weak self] in self?.onFocus?(first) }
            addSubview(chip)
            chips.append(chip)
        }
        apply.isEnabled = session.openCount == 0
        apply.toolTip =
            session.openCount == 0
            ? "Put the chosen versions into the file and save it"
            : "Choose a side for every difference first"
        needsLayout = true
    }

    private func updateMessage() {
        message.stringValue = ConflictBanner.sentence(conflict: conflict)
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        let control = Dims.bannerButtonHeight
        var right = bounds.width - Dims.barPadding
        for button in [apply, cancel] {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: right - width, y: (height - control) / 2, width: width, height: control)
            right -= width + Dims.barGap
        }
        separator.frame = NSRect(
            x: right - 1,
            y: (height - Dims.separatorHeight) / 2,
            width: 1,
            height: Dims.separatorHeight
        )
        right -= 1 + Dims.barGap
        for button in [down, up] {
            button.frame = NSRect(x: right - control, y: (height - control) / 2, width: control, height: control)
            right -= control + DesignTokens.Space.s2
        }
        right -= Dims.barGap - DesignTokens.Space.s2
        for chip in chips.reversed() {
            let width = chip.fittingWidth
            chip.frame = NSRect(
                x: right - width,
                y: (height - Dims.mergeChipHeight) / 2,
                width: width,
                height: Dims.mergeChipHeight
            )
            right -= width + Dims.barGap
        }
        let countWidth = count.fittingWidth
        place(count, x: right - countWidth, height: height, width: countWidth)
        right -= countWidth + Dims.barGap
        var x = Dims.barPadding
        if !star.isHidden {
            let width = star.fittingWidth
            place(star, x: x, height: height, width: width)
            x += width + Dims.barGap - DesignTokens.Space.s4
        }
        place(message, x: x, height: height, width: max(0, right - x))
    }
}

/// A chip of the comparison toolbar: `● 1 claude's`, `● 2 not chosen`.
private final class MergeChip: Surface {
    var onPress: (() -> Void)?
    var isCurrent = false {
        didSet {
            background = isCurrent ? Theme.Color.surfaceSelected : nil
            label.color =
                isCurrent ? Theme.Color.textPrimary : (open ? Theme.Color.statusWaiting : Theme.Color.textBody)
        }
    }
    private let open: Bool
    private let dot: StatusDotView
    private let number: TextLabel
    private let label: TextLabel

    init(count: Int, word: String, open: Bool) {
        self.open = open
        dot = StatusDotView(open ? .waiting : .done, diameter: Metrics.dotMedium)
        number = TextLabel("\(count)", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        label = TextLabel(
            word,
            style: DesignTokens.Text.small,
            color: open ? Theme.Color.statusWaiting : Theme.Color.textBody
        )
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        [dot, number, label].forEach(addSubview)
        showsPointingHand = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        DesignTokens.Space.s8 * 2 + Metrics.dotMedium + DesignTokens.Space.s6 * 2 + number.fittingWidth
            + label.fittingWidth - DesignTokens.Space.s4 * 2
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s8
        let dotSize = Metrics.dotMedium
        dot.frame = NSRect(x: x, y: (height - dotSize) / 2, width: dotSize, height: dotSize)
        x += dotSize + DesignTokens.Space.s6
        let numberWidth = number.fittingWidth
        place(number, x: x, height: height, width: numberWidth)
        x += numberWidth + DesignTokens.Space.s6 - DesignTokens.Space.s4
        place(label, x: x, height: height, width: bounds.width - x)
    }

    override package func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

// MARK: - Delete

/// Delete… from the tree: a small confirmation; the file goes to the macOS Trash.
enum TrashDialog {
    static func make(_ request: DeleteRequest, absolutePath: String, answer: @escaping (Bool) -> Void) -> DialogView {
        let name = (request.path as NSString).lastPathComponent
        let first = TextLabel(
            "It goes to the macOS Trash; you can put it back from there.",
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        ).wraps()
        let path = TextLabel(absolutePath, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        path.lineBreakMode = .byTruncatingMiddle
        var parts: [NSView] = [first, path]
        if request.isFolder, request.fileCount > 0 {
            let files = request.fileCount == 1 ? "The 1 file inside goes" : "The \(request.fileCount) files inside go"
            parts.append(TextLabel("\(files) with it.", style: DesignTokens.Text.small, color: Theme.Color.textBody))
        }
        if request.closesTabs {
            parts.append(TextLabel("Its tab closes too.", style: DesignTokens.Text.small, color: Theme.Color.textMuted))
        }
        let cancel = ChromeButton("Cancel", style: .plain)
        let trash = ChromeButton("Move to Trash", style: .destructive)
        let dialog = DialogView(
            title: "Delete \(name)?",
            width: FilesMetrics.deleteDialogWidth,
            body: TextDialogBody(parts, spacing: DesignTokens.Space.s6),
            hint: "↵ move to Trash · Esc cancel",
            buttons: [cancel, trash]
        )
        cancel.onPress = { answer(false) }
        trash.onPress = { answer(true) }
        dialog.onCancel = { answer(false) }
        dialog.onDefault = { answer(true) }
        return dialog
    }
}
