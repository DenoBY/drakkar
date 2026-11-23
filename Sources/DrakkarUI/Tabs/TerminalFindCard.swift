import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal

/// Sizes of find in a terminal: a card over the top right of the text, 8 below the pane header and 16
/// off the right edge, so the scroller stays clear.
enum TerminalFindMetrics {
    static let top = DesignTokens.Space.s8
    static let trailing = DesignTokens.Space.s16
    static let height = FilesMetrics.findRowHeight
    /// The card's padding: `0 4px 0 5px`.
    static let leadingPadding = Scale.length(5)
    static let trailingPadding = DesignTokens.Space.s4
    static let gap = DesignTokens.Space.s6
    static let fieldWidth = Scale.length(236)
    /// The field never gets narrower than this in a narrow pane; the card is cut at the left instead.
    static let minFieldWidth = Scale.length(120)
    /// The counter's room, so the arrows do not jump as `3 of 17` becomes `12 of 17`.
    static let countWidth = Scale.length(64)
    static let button = DesignTokens.Size.controlSm
}

/// What the counter of find in a terminal shows.
enum TerminalFindCounter: Equatable {
    /// Nothing typed.
    case blank
    /// The current match counted from the top, and how many there are.
    case position(Int, of: Int)
    /// The search found nothing: `No matches` in red.
    case none

    /// The counter for `search`; while the search has no answer yet, the one `shown` stays, so typing
    /// does not flash `No matches` between two counts.
    static func next(for search: TerminalSearch?, shown: Self) -> Self {
        guard let search, !search.needle.isEmpty else { return .blank }
        switch search.total {
        case nil: return shown
        case 0?: return .none
        case let total?: return search.position.map { .position($0, of: total) } ?? shown
        }
    }

    var text: String {
        switch self {
        case .blank: ""
        case .position(let index, let total): SearchCounter.position(index - 1, of: total)
        case .none: SearchCounter.none
        }
    }
}

/// A key that find in a terminal takes while it is open.
enum TerminalFindKey: Equatable {
    case move(TerminalSearchDirection)
    case close

    /// ⌘G and ⇧⌘G move from the field and from the terminal alike; Esc closes only from the field, since
    /// in the terminal it belongs to the program (an agent stops on it).
    init?(characters: String?, keyCode: UInt16, flags: NSEvent.ModifierFlags, inField: Bool) {
        let flags = flags.intersection([.command, .shift, .option, .control])
        let escapeKeyCode: UInt16 = 0x35
        if keyCode == escapeKeyCode, flags.isEmpty, inField {
            self = .close
        } else if characters?.lowercased() == "g", flags == .command {
            self = .move(.older)
        } else if characters?.lowercased() == "g", flags == [.command, .shift] {
            self = .move(.newer)
        } else {
            return nil
        }
    }
}

/// Find in a terminal (⌘F): the editor's find field, the counter, the arrows and ×, on a card over the
/// text that leaves the terminal its size; its border sets it off, with no shadow.
///
/// libghostty searches without case and without regular expressions, so the card has no options.
package final class TerminalFindCard: Surface, NSTextFieldDelegate {
    var onQueryChange: ((String) -> Void)?
    var onMove: ((TerminalSearchDirection) -> Void)?
    var onClose: (() -> Void)?
    /// What the counter shows now.
    private(set) var counter = TerminalFindCounter.blank

    private let fieldBox = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let searchIcon = IconView(.search, size: FilesMetrics.tabIcon, color: Theme.Color.textMuted)
    private let field = PlainField(font: FilesFonts.findField, placeholder: "Find")
    private let count = TextLabel(
        "",
        font: DesignTokens.Text.monoSmall.resized(to: FilesMetrics.findBarOptionFont),
        color: Theme.Color.textBody
    )
    private let older = PathButton(path: FilesIcon.chevronUp, iconSize: FilesMetrics.tabIcon)
    private let newer = PathButton(path: FilesIcon.chevronDown, iconSize: FilesMetrics.tabIcon)
    private let close = ChromeButton(icon: .close, style: .toolbar)

    init() {
        super.init(
            background: Theme.Color.surfaceSidebar,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        field.delegate = self
        field.setAccessibilityLabel("Find in terminal")
        older.toolTip = "Older match (↵, ⌘G)"
        older.setAccessibilityLabel("Older match")
        newer.toolTip = "Newer match (⇧↵, ⇧⌘G)"
        newer.setAccessibilityLabel("Newer match")
        older.onPress = { [weak self] in self?.onMove?(.older) }
        newer.onPress = { [weak self] in self?.onMove?(.newer) }
        close.iconSize = FilesMetrics.tabCloseIcon
        close.toolTip = "Close find (Esc)"
        close.setAccessibilityLabel("Close find")
        close.onPress = { [weak self] in self?.onClose?() }
        [searchIcon, field].forEach(fieldBox.addSubview)
        [fieldBox, count, older, newer, close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The text in the field.
    var query: String {
        field.stringValue
    }

    /// Puts `text` in the field, as ⌘F does with a selection; a selection over several lines goes in as one line,
    /// its breaks as spaces, since the field shows one line and a terminal line never holds a break.
    func setQuery(_ text: String) {
        field.stringValue = Self.oneLine(text)
    }

    /// `text` with each run of line breaks, and the spaces around it, as one space; text on one line stays as it is.
    static func oneLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Focuses the field with its text selected.
    func focusField() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Whether the keyboard is in the field.
    package var hasFocus: Bool {
        guard let editor = window?.firstResponder as? NSText else { return false }
        return editor.delegate === field
    }

    /// Shows the counter and the field's frame for `search`.
    func show(_ search: TerminalSearch?) {
        counter = TerminalFindCounter.next(for: search, shown: counter)
        let failed = counter == .none
        count.stringValue = counter.text
        count.color = failed ? Theme.Color.statusError : Theme.Color.textBody
        fieldBox.border =
            switch counter {
            case .blank: Theme.Color.borderControl
            case .position: Theme.Color.accent
            case .none: Theme.Color.statusError
            }
        older.isEnabled = !failed
        newer.isEnabled = !failed
        needsLayout = true
    }

    /// The card's width with the field at its full width, or narrower down to its least.
    func width(fitting room: CGFloat) -> CGFloat {
        let fixed = width(field: 0)
        return max(fixed + TerminalFindMetrics.minFieldWidth, min(fixed + TerminalFindMetrics.fieldWidth, room))
    }

    private func width(field: CGFloat) -> CGFloat {
        typealias Dims = TerminalFindMetrics
        let countWidth = max(Dims.countWidth, count.fittingWidth)
        return Dims.leadingPadding + field + countWidth + Dims.button * 3 + Dims.gap * 4 + Dims.trailingPadding
    }

    // MARK: - Field delegate

    package func controlTextDidChange(_ notification: Notification) {
        onQueryChange?(field.stringValue)
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            onMove?(shift ? .newer : .older)
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
        default:
            return false
        }
        return true
    }

    // MARK: - Mouse and layout

    /// A click beside the field puts the keyboard in it; it never reaches the terminal under the card.
    override package func mouseDown(with event: NSEvent) {
        focusField()
    }

    override package func layout() {
        super.layout()
        typealias Dims = TerminalFindMetrics
        let height = bounds.height
        let fieldWidth = max(0, bounds.width - width(field: 0))
        let fieldHeight = DesignTokens.Size.control
        var x = Dims.leadingPadding
        fieldBox.frame = NSRect(x: x, y: (height - fieldHeight) / 2, width: fieldWidth, height: fieldHeight)
        layoutField()
        x += fieldWidth + Dims.gap
        let countWidth = max(Dims.countWidth, count.fittingWidth)
        place(count, x: x, height: height, width: countWidth)
        x += countWidth + Dims.gap
        for button in [older, newer, close] as [NSView] {
            button.frame = NSRect(x: x, y: (height - Dims.button) / 2, width: Dims.button, height: Dims.button)
            x += Dims.button + Dims.gap
        }
    }

    private func layoutField() {
        let box = fieldBox.bounds
        let icon = FilesMetrics.tabIcon
        let padding = DesignTokens.Space.s8
        searchIcon.frame = NSRect(x: padding, y: (box.height - icon) / 2, width: icon, height: icon)
        let x = padding + icon + padding
        let fieldHeight = field.fittingSize.height
        field.frame = NSRect(
            x: x,
            y: (box.height - fieldHeight) / 2,
            width: max(0, box.width - x - padding),
            height: fieldHeight
        )
    }
}
