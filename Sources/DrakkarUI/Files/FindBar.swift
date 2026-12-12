import AppKit
import DrakkarCore
import DrakkarState

/// The find bar of an editor (⌘F, ⌘R with Replace) and of Review's diff (⌘F, no Replace): this file only.
package final class FindBar: Surface, NSTextFieldDelegate {
    /// False in Review, which only reads files: no chevron and no Replace row, the field at the left edge.
    let offersReplace: Bool
    var onChange: (() -> Void)?
    var onMove: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    var onReplace: ((Bool) -> Void)?
    var isOpen = false
    /// False over a Markdown preview: Replace edits the source, so the chevron is disabled.
    var allowsReplace = true {
        didSet {
            guard allowsReplace != oldValue else { return }
            if !allowsReplace { showsReplace = false }
            updateReplaceTip()
        }
    }
    /// The shortcut Settings › Keymap gives Replace, which the chevrons' tooltip names.
    var replaceKeys: String? {
        didSet {
            if replaceKeys != oldValue { updateReplaceTip() }
        }
    }
    /// Settings › Keymap, for the keys of the find options.
    var keymap: [String: String] {
        get { field.keymap }
        set { field.keymap = newValue }
    }
    var showsReplace = false {
        didSet {
            if showsReplace, !allowsReplace || !offersReplace {
                showsReplace = false
                return
            }
            replaceRow.isHidden = !showsReplace
            chevron.isHidden = false
            updateChevron()
            superview?.needsLayout = true
        }
    }

    private let chevron = PathButton(
        path: FilesIcon.chevronDown,
        iconSize: FilesMetrics.treeChevron,
        lineWidth: FilesMetrics.chevronStroke
    )
    private let chevronRight = PathButton(
        path: "m9 6 6 6-6 6",
        iconSize: FilesMetrics.treeChevron,
        lineWidth: FilesMetrics.chevronStroke
    )
    private let fieldBox = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let searchIcon = IconView(.search, size: FilesMetrics.tabIcon, color: Theme.Color.textMuted)
    private let field = FindQueryField(font: FilesFonts.findField, placeholder: "")
    private let matchCase = OptionToggle("Aa", hint: "Match case", fontSize: FilesMetrics.findBarOptionFont)
    private let words = OptionToggle("W", hint: "Whole words", fontSize: FilesMetrics.findBarOptionFont)
    private let regex = OptionToggle(
        ".*",
        hint: "Regex: the query is a regular expression",
        fontSize: FilesMetrics.findBarOptionFont
    )
    private let count = TextLabel(
        "",
        font: DesignTokens.Text.monoSmall.resized(to: FilesMetrics.findBarOptionFont),
        color: Theme.Color.textBody
    )
    private let previous = PathButton(path: FilesIcon.chevronUp, iconSize: FilesMetrics.tabIcon)
    private let next = PathButton(path: FilesIcon.chevronDown, iconSize: FilesMetrics.tabIcon)
    /// What to do about a regex problem, after the arrows.
    private let hint = TextLabel(
        "",
        font: DesignTokens.Text.caption.resized(to: FilesMetrics.findBarOptionFont),
        color: Theme.Color.textMuted
    )
    private let close = ChromeButton(icon: .close, style: .toolbar)
    private let replaceRow = FlippedView()
    private let replaceBox = FieldSurface()
    private let replaceIcon = PathButton(path: FilesIcon.replace, iconSize: FilesMetrics.tabIcon)
    private let replaceField = NSTextField()
    private let replaceOne = ChromeButton("Replace", style: .secondary)
    private let replaceAll = ChromeButton("Replace all", style: .secondary)

    init(offersReplace: Bool = true) {
        self.offersReplace = offersReplace
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        for text in [field, replaceField] {
            text.isBordered = false
            text.drawsBackground = false
            text.focusRingType = .none
            text.font = FilesFonts.findField
            text.textColor = Theme.Color.textPrimary.nsColor
            text.delegate = self
            text.cell?.isScrollable = true
            text.cell?.wraps = false
        }
        replaceBox.input = replaceField
        replaceField.placeholderAttributedString = NSAttributedString(
            string: "Replace with",
            attributes: [.font: FilesFonts.findField, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        chevron.color = Theme.Color.textMuted
        chevronRight.color = Theme.Color.textMuted
        updateReplaceTip()
        chevron.onPress = { [weak self] in self?.showsReplace.toggle() }
        chevronRight.onPress = { [weak self] in self?.showsReplace.toggle() }
        replaceIcon.color = Theme.Color.textMuted
        previous.toolTip = "Previous match (⇧⌘G)"
        next.toolTip = "Next match (⌘G)"
        previous.onPress = { [weak self] in self?.onMove?(true) }
        next.onPress = { [weak self] in self?.onMove?(false) }
        for toggle in [matchCase, words, regex] {
            toggle.onToggle = { [weak self] _ in self?.onChange?() }
        }
        field.toggles = [.matchCase: matchCase, .wholeWords: words, .regex: regex]
        close.iconSize = FilesMetrics.tabCloseIcon
        close.toolTip = "Close find (Esc)"
        close.onPress = { [weak self] in self?.onClose?() }
        for button in [replaceOne, replaceAll] {
            button.textFont = DesignTokens.Text.small.nsFont
            button.textColor = Theme.Color.textPrimary
        }
        replaceOne.onPress = { [weak self] in self?.onReplace?(false) }
        replaceAll.onPress = { [weak self] in self?.onReplace?(true) }
        [searchIcon, field, matchCase, words, regex].forEach(fieldBox.addSubview)
        [replaceIcon, replaceField].forEach(replaceBox.addSubview)
        [replaceBox, replaceOne, replaceAll].forEach(replaceRow.addSubview)
        [chevron, chevronRight, fieldBox, count, previous, next, hint, close, replaceRow].forEach(addSubview)
        replaceRow.isHidden = true
        updateChevron()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Height of the bar: one row, two with Replace.
    var height: CGFloat {
        FilesMetrics.findRowHeight + (showsReplace ? FilesMetrics.findReplaceRow : 0)
    }

    /// What to look for.
    var query: TextQuery {
        TextQuery(field.stringValue, matchCase: matchCase.isOn, wholeWords: words.isOn, isRegex: regex.isOn)
    }

    /// The Replace with text.
    var replacement: String {
        replaceField.stringValue
    }

    func setText(_ text: String) {
        field.stringValue = text
    }

    /// Focuses the query, or the Replace with field, selecting its text.
    func focus(replace: Bool = false) {
        let target = replace ? replaceField : field
        window?.makeFirstResponder(target)
        target.currentEditor()?.selectAll(nil)
    }

    /// Why the regular expression found nothing; `nil` when it ran.
    var problem: RegexProblem?

    func showCount(current: Int?, total: Int) {
        let isEmpty = field.stringValue.isEmpty
        let shownProblem = isEmpty ? nil : problem
        let failed = !isEmpty && (shownProblem != nil || total == 0)
        if isEmpty {
            count.stringValue = ""
            fieldBox.border = Theme.Color.borderControl
        } else {
            let position = total == 0 ? SearchCounter.none : SearchCounter.position(current ?? 0, of: total)
            count.stringValue = shownProblem?.label ?? position
            count.color = failed ? Theme.Color.statusError : Theme.Color.textBody
            fieldBox.border = failed ? Theme.Color.statusError : Theme.Color.accent
        }
        previous.isEnabled = !failed
        next.isEnabled = !failed
        hint.stringValue = shownProblem?.hint ?? ""
        // The hint is short and a narrow window cuts it shorter; the tooltip explains in full.
        let explanation = shownProblem?.explanation(on: .thisFile)
        hint.toolTip = explanation
        count.toolTip = explanation
        needsLayout = true
    }

    private func updateReplaceTip() {
        let tip =
            allowsReplace
            ? replaceKeys.map { "Replace (\($0))" } ?? "Replace" : "Replace works in Editor and Split"
        for button in [chevron, chevronRight] {
            button.isEnabled = allowsReplace
            button.toolTip = tip
        }
    }

    private func updateChevron() {
        chevron.isHidden = !offersReplace || !showsReplace
        chevronRight.isHidden = !offersReplace || showsReplace
    }

    /// The match ↵ and ⌘G move to from `current`, or ⇧↵ and ⇧⌘G when `backwards`: round past either end.
    ///
    /// - Parameters:
    ///   - current: The current match; `nil` when none is, so the first or the last one comes next.
    ///   - count: How many matches there are.
    ///   - backwards: True for the previous match.
    /// - Returns: The index of the match to make current; `nil` without matches.
    static func step(from current: Int?, count: Int, backwards: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return backwards ? count - 1 : 0 }
        return (current + (backwards ? -1 : 1) + count) % count
    }

    // MARK: - Field delegate

    package func controlTextDidChange(_ notification: Notification) {
        if (notification.object as? NSTextField) === field { onChange?() }
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if control === replaceField {
                onReplace?(false)
            } else {
                onMove?(NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }

    // MARK: - Layout

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let row = Dims.findRowHeight
        let gap = DesignTokens.Space.s8
        let control = Dims.bannerButtonHeight
        var x = DesignTokens.Space.s10
        if offersReplace {
            for button in [chevron, chevronRight] {
                button.frame = NSRect(x: x, y: (row - control) / 2, width: Dims.findChevronWidth, height: control)
            }
            x += Dims.findChevronWidth + gap
        }
        let fieldHeight = DesignTokens.Size.control
        let fieldWidth = min(Dims.findFieldWidth, max(0, bounds.width - x - Dims.findBarReserve))
        fieldBox.frame = NSRect(x: x, y: (row - fieldHeight) / 2, width: fieldWidth, height: fieldHeight)
        layoutField(in: fieldBox, icon: searchIcon, field: field, toggles: [matchCase, words, regex])
        x += fieldWidth + gap
        // The count takes only the room its text needs, so the arrows sit right after the field.
        let countWidth = count.stringValue.isEmpty ? 0 : count.fittingWidth
        place(count, x: x, height: row, width: countWidth)
        x += countWidth + (countWidth > 0 ? gap : 0)
        let groupX = x
        for button in [previous, next] {
            button.frame = NSRect(
                x: x,
                y: (row - Dims.findBarOptionHeight) / 2,
                width: Dims.findBarOption,
                height: Dims.findBarOptionHeight
            )
            x += Dims.findBarOption
        }
        let right = bounds.width - Dims.barPadding
        close.frame = NSRect(x: right - control, y: (row - control) / 2, width: control, height: control)
        let hintX = x + gap
        place(hint, x: hintX, height: row, width: min(hint.fittingWidth, max(0, close.frame.minX - gap - hintX)))
        replaceRow.frame = NSRect(
            x: 0,
            y: row - DesignTokens.Space.s2,
            width: bounds.width,
            height: Dims.findReplaceRow
        )
        let replaceX = Dims.findReplaceIndent
        replaceBox.frame = NSRect(x: replaceX, y: 0, width: fieldWidth, height: fieldHeight)
        layoutField(in: replaceBox, icon: replaceIcon, field: replaceField, toggles: [])
        var buttonX = groupX
        for button in [replaceOne, replaceAll] {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: buttonX, y: (fieldHeight - control) / 2, width: width, height: control)
            buttonX += width + gap
        }
    }

    private func layoutField(in box: NSView, icon: NSView, field: NSTextField, toggles: [OptionToggle]) {
        typealias Dims = FilesMetrics
        let height = box.bounds.height
        let iconSize = Dims.tabIcon
        icon.frame = NSRect(x: DesignTokens.Space.s8, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        var right = box.bounds.width - DesignTokens.Space.s2 - 1
        for toggle in toggles.reversed() {
            toggle.frame = NSRect(
                x: right - Dims.findBarOption,
                y: (height - Dims.findBarOptionHeight) / 2,
                width: Dims.findBarOption,
                height: Dims.findBarOptionHeight
            )
            right -= Dims.findBarOption + DesignTokens.Space.s2
        }
        let x = DesignTokens.Space.s8 + iconSize + DesignTokens.Space.s8
        let fieldHeight = field.fittingSize.height
        field.frame = NSRect(
            x: x,
            y: (height - fieldHeight) / 2,
            width: max(0, right - x - DesignTokens.Space.s4),
            height: fieldHeight
        )
    }
}
