import AppKit
import DrakkarCore
import DrakkarState

// MARK: - File tabs

/// The row of file tabs: name, the copy it belongs to, a close button; the active one lit.
final class FileTabStrip: FlippedView {
    private let store: FilesStore
    private let background = TabStripBackground()
    private var tabs: [FileTabView] = []
    private var loop: ObservationLoop?

    init(store: FilesStore) {
        self.store = store
        super.init(frame: .zero)
        addSubview(background)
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
                addSubview(tab)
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
        var x: CGFloat = 0
        let available = bounds.width
        let widths = tabs.map(\.fittingWidth)
        // Too many tabs share the width instead of scrolling off the right edge.
        let total = widths.reduce(0, +)
        let scale = total > available && total > 0 ? available / total : 1
        for (tab, width) in zip(tabs, widths) {
            let tabWidth = (width * scale).rounded(.down)
            tab.frame = NSRect(x: x, y: 0, width: tabWidth, height: bounds.height)
            x += tabWidth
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
            icon.color = name.color
        }
    }
    var copyName = "" {
        didSet {
            copy.stringValue = copyName
            toolTip = "\(copyName) · \(document.path)"
        }
    }
    private let icon = IconView(.file, size: FilesMetrics.tabIcon, color: Theme.Color.textBody)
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
            self.dirty.style = document.conflict != nil ? .waiting : (document.isDirty ? .idle : .hidden)
            self.needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        typealias Dims = FilesMetrics
        return Dims.tabLeftPadding + Dims.tabIcon + Dims.tabGap + name.fittingWidth + DesignTokens.Space.s6
            + copy.fittingWidth + DesignTokens.Space.s6 + Dims.tabClose + Dims.tabRightPadding
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        accentLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.activeTabLine)
        var x = Dims.tabLeftPadding
        icon.frame = NSRect(x: x, y: (height - Dims.tabIcon) / 2, width: Dims.tabIcon, height: Dims.tabIcon)
        x += Dims.tabIcon + Dims.tabGap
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

// MARK: - Editor bar

/// The bar over the code: where the file is, its changes, the save state, Find and Review.
package final class EditorBar: Surface {
    var onFind: (() -> Void)?
    var onReview: (() -> Void)?
    var reviewEnabled = true {
        didSet { review.isHidden = !reviewEnabled }
    }
    private let path = TextLabel("", font: FilesFonts.codeSmall, color: Theme.Color.textMuted)
    private let stat = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let saveDot = StatusDotView(.done, diameter: Metrics.dotMedium)
    private let saveWord = TextLabel("Saved", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let find = ChromeButton("Find", icon: .search, style: .outline)
    private let review = ChromeButton("Review", style: .outline)

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.bottom]
        find.keyHint = "⌘F"
        find.iconSize = FilesMetrics.tabIcon
        find.toolTip = "Find in this file (⌘F); the find bar also searches the project"
        find.onPress = { [weak self] in self?.onFind?() }
        review.keyHint = "⌘R"
        review.onPress = { [weak self] in self?.onReview?() }
        [path, stat, saveDot, saveWord, find, review].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ document: EditorDocument, projectName: String, copyName: String) {
        let font = FilesFonts.codeSmall
        let copyPart = document.copy.lastPathComponent == projectName ? "" : ".worktrees/\(copyName)/"
        let text = NSMutableAttributedString(
            string: "\(projectName)/\(copyPart)\(document.folder)",
            attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        text.append(
            NSAttributedString(
                string: document.name,
                attributes: [.font: font, .foregroundColor: Theme.Color.textPrimary.nsColor]
            )
        )
        path.attributedStringValue = text
        path.toolTip = document.url.path(percentEncoded: false)
        review.toolTip = "Review \(copyName): switches to Workspaces (⌘R)"
        if let changes = document.changes, changes.additions + changes.deletions > 0 || changes.against == "not in git"
        {
            let mono = FilesFonts.monoSmall
            let line = NSMutableAttributedString(
                string: "+\(changes.additions)",
                attributes: [.font: mono, .foregroundColor: Theme.Color.statusDone.nsColor]
            )
            line.append(
                NSAttributedString(
                    string: " −\(changes.deletions)",
                    attributes: [.font: mono, .foregroundColor: Theme.Color.statusError.nsColor]
                )
            )
            line.append(
                NSAttributedString(
                    string: " \(changes.against)",
                    attributes: [.font: mono, .foregroundColor: Theme.Color.textMuted.nsColor]
                )
            )
            stat.attributedStringValue = line
            stat.isHidden = false
        } else {
            stat.isHidden = true
        }
        switch (document.conflict, document.saveState) {
        case (.some, _):
            saveDot.style = .waiting
            saveWord.stringValue = "Not saved · conflict"
            saveWord.color = Theme.Color.statusWaiting
            saveWord.toolTip = "Saving is paused until you choose a version below"
        case (nil, .saved):
            saveDot.style = .done
            saveWord.stringValue = "Saved"
            saveWord.color = Theme.Color.textMuted
            saveWord.toolTip = "Saved to disk"
        case (nil, .unsaved):
            saveDot.style = .idle
            saveWord.stringValue = "Not saved"
            saveWord.color = Theme.Color.textMuted
            saveWord.toolTip = "Saved by itself after a pause in typing, or now with ⌘S"
        case (nil, .failed(let message)):
            saveDot.style = .error
            saveWord.stringValue = "Not saved"
            saveWord.color = Theme.Color.statusError
            saveWord.toolTip = message
        }
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var right = bounds.width - Dims.barPadding
        for button in [review, find] where !button.isHidden {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(
                x: right - width,
                y: (height - DesignTokens.Size.control) / 2,
                width: width,
                height: DesignTokens.Size.control
            )
            right -= width + Dims.barGap
        }
        let wordWidth = saveWord.fittingWidth
        place(saveWord, x: right - wordWidth, height: height, width: wordWidth)
        let dot = Metrics.dotMedium
        saveDot.frame = NSRect(
            x: right - wordWidth - DesignTokens.Space.s6 - dot,
            y: (height - dot) / 2,
            width: dot,
            height: dot
        )
        right = saveDot.frame.minX - Dims.barGap
        var x = Dims.barPadding
        let pathWidth = min(path.fittingWidth, max(0, right - x))
        place(path, x: x, height: height, width: pathWidth)
        x += pathWidth + Dims.barGap - DesignTokens.Space.s4
        if !stat.isHidden {
            place(stat, x: x, height: height, width: min(stat.fittingWidth, max(0, right - x)))
        }
    }
}

// MARK: - Banner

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
    private var clock: Task<Void, Never>?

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
        didSet { if isHidden { stopClock() } }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopClock() }
    }

    func show(_ conflict: ExternalChange) {
        self.conflict = conflict
        let gone = conflict.kind.isGone
        show.isHidden = gone
        take.isHidden = gone
        close.isHidden = !gone
        take.title = conflict.agent.map { "Take \($0)'s" } ?? "Take the disk version"
        take.toolTip = "Drop your unsaved edits and load \(conflict.agent.map { "\($0)'s" } ?? "the") version"
        keep.toolTip =
            conflict.kind == .deleted
            ? "Write your version back to disk" : "Save your version over the one on disk"
        star.isHidden = conflict.agent == nil
        updateMessage()
        startClock()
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

    private func startClock() {
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                self.updateMessage()
            }
        }
    }

    private func stopClock() {
        clock?.cancel()
        clock = nil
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

    func show(_ session: MergeSession, agentText: String) {
        star.isHidden = session.agent == nil
        message.stringValue = agentText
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
