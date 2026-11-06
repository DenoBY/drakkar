import AppKit
import DrakkarCore
import DrakkarState

/// Text made of runs in different fonts and colours: `+56 −8 · 3 files`.
struct RichText {
    private(set) var value = NSMutableAttributedString()
    private let paragraph: NSParagraphStyle?

    /// Creates empty text; `lineGap` is the space under each of its lines.
    init(lineGap: CGFloat? = nil) {
        paragraph = lineGap.map { gap in
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = gap
            return style
        }
    }

    /// Appends a run.
    @discardableResult
    func add(_ text: String, _ font: NSFont, _ color: RGBA) -> RichText {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.nsColor]
        if let paragraph { attributes[.paragraphStyle] = paragraph }
        value.append(NSAttributedString(string: text, attributes: attributes))
        return self
    }

    /// A label showing the text.
    func label() -> TextLabel {
        let label = TextLabel("", font: DesignTokens.Text.body.nsFont, color: Theme.Color.textBody)
        label.attributedStringValue = value
        return label
    }

    /// `+56 −8` in the diff colours; `±0` when nothing changed.
    static func counts(_ additions: Int, _ deletions: Int, font: NSFont) -> RichText {
        let text = RichText()
        if additions == 0 && deletions == 0 {
            return text.add("±0", font, Theme.Color.statusDone)
        }
        if additions > 0 { text.add("+\(additions)", font, Theme.Color.statusDone) }
        if deletions > 0 { text.add((additions > 0 ? " " : "") + "−\(deletions)", font, Theme.Color.statusError) }
        return text
    }
}

/// Whole file / Changes / Final in the review header, with their keys.
package final class ReviewModeSwitch: Surface {
    struct Choice {
        var title: String
        var key: String
        var hint: String?
    }

    var selectedIndex = 0 {
        didSet { update() }
    }
    var onChange: ((Int) -> Void)?
    private var buttons: [Segment] = []

    init(_ choices: [Choice]) {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.md
        )
        for (index, choice) in choices.enumerated() {
            let button = Segment(choice)
            button.onPress = { [weak self] in
                guard let self, self.selectedIndex != index else { return }
                self.selectedIndex = index
                self.onChange?(index)
            }
            buttons.append(button)
            addSubview(button)
        }
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var fittingSize: NSSize {
        let inset = ReviewMetrics.modePadding + 1
        let widths = buttons.map(\.fittingWidth).reduce(0, +)
        let gaps = CGFloat(max(0, buttons.count - 1)) * DesignTokens.Space.s2
        return NSSize(width: widths + gaps + inset * 2, height: ReviewMetrics.modeHeight + inset * 2)
    }

    override package func layout() {
        super.layout()
        let inset = ReviewMetrics.modePadding + 1
        var x = inset
        for button in buttons {
            button.frame = NSRect(x: x, y: inset, width: button.fittingWidth, height: ReviewMetrics.modeHeight)
            x += button.fittingWidth + DesignTokens.Space.s2
        }
    }

    private func update() {
        for (index, button) in buttons.enumerated() { button.isSelected = index == selectedIndex }
    }

    private final class Segment: Surface {
        var onPress: (() -> Void)?
        var isSelected = false {
            didSet {
                background = isSelected ? Theme.Color.surfacePressed : nil
                title.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
                key.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
            }
        }
        private let title: TextLabel
        private let key: TextLabel

        init(_ choice: Choice) {
            title = TextLabel(choice.title, style: DesignTokens.Text.small, color: Theme.Color.textBody)
            key = TextLabel(choice.key, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
            super.init(cornerRadius: DesignTokens.Radius.sm)
            toolTip = choice.hint
            showsPointingHand = true
            addSubview(title)
            addSubview(key)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        var fittingWidth: CGFloat {
            ReviewMetrics.modeSegmentPadding * 2 + title.fittingWidth + DesignTokens.Space.s6 + key.fittingWidth
        }

        override func layout() {
            super.layout()
            let x = ReviewMetrics.modeSegmentPadding
            place(title, x: x, height: bounds.height, width: title.fittingWidth)
            place(
                key,
                x: x + title.fittingWidth + DesignTokens.Space.s6,
                height: bounds.height,
                width: key.fittingWidth
            )
        }

        override func mouseDown(with event: NSEvent) {
            onPress?()
        }

        override func isAccessibilityElement() -> Bool { true }

        override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }

        override func accessibilityLabel() -> String? { title.stringValue }

        override func accessibilityValue() -> Any? { isSelected }

        override func accessibilityPerformPress() -> Bool {
            guard let onPress else { return false }
            onPress()
            return true
        }
    }
}

/// `[ Uncommitted | vs main ▾ ]` in the review header: what the changes are compared with.
package final class ReviewCompareSwitch: Surface {
    /// Uncommitted was pressed.
    var onUncommitted: (() -> Void)?
    /// The "vs" side was pressed; it opens the base list when already on, from the segment given.
    var onBase: ((NSView) -> Void)?
    private let uncommitted = Segment(title: "Uncommitted", base: nil)
    private let base = Segment(title: "vs ", base: "")

    init() {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.md
        )
        uncommitted.onPress = { [weak self] in self?.onUncommitted?() }
        base.onPress = { [weak self] in
            guard let self else { return }
            self.onBase?(self.base)
        }
        addSubview(uncommitted)
        addSubview(base)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Presses the "vs" side, as a click does: the harness opens the base list with it.
    package func pressBase() {
        onBase?(base)
    }

    /// Shows which side is on and the base of the "vs" side.
    ///
    /// - Parameters:
    ///   - comparison: The side that is on.
    ///   - branch: The base branch.
    ///   - label: What the switch says instead of the branch, such as `vs fix-reattach (parent)`.
    func show(_ comparison: ReviewComparison, base branch: String, label: String? = nil) {
        uncommitted.isSelected = comparison == .uncommitted
        base.isSelected = comparison == .sinceBase
        let (name, note) = Self.split(label, branch: branch)
        base.setBase(name, note: note)
        needsLayout = true
    }

    /// `vs fix-reattach (parent)` → `fix-reattach` and `(parent)`; the branch alone without a label.
    private static func split(_ label: String?, branch: String) -> (String, String?) {
        guard var text = label else { return (branch, nil) }
        if text.hasPrefix("vs ") { text.removeFirst("vs ".count) }
        guard text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards) else { return (text, nil) }
        return (String(text[..<open.lowerBound]), String(text[text.index(after: open.lowerBound)...]))
    }

    override package var fittingSize: NSSize {
        let inset = ReviewMetrics.modePadding + 1
        let width = uncommitted.fittingWidth + DesignTokens.Space.s2 + base.fittingWidth + inset * 2
        return NSSize(width: width, height: ReviewMetrics.compareHeight + inset * 2)
    }

    /// The narrowest the switch gets in a narrow header: both sides stay, their words down to `…`.
    package var minimumWidth: CGFloat {
        let inset = ReviewMetrics.modePadding + 1
        return uncommitted.minimumWidth + DesignTokens.Space.s2 + base.minimumWidth + inset * 2
    }

    /// Narrower than it wants to be, the base gives up room first, then Uncommitted.
    override package func layout() {
        super.layout()
        let inset = ReviewMetrics.modePadding + 1
        let height = ReviewMetrics.compareHeight
        let room = bounds.width - inset * 2 - DesignTokens.Space.s2
        let excess = max(0, uncommitted.fittingWidth + base.fittingWidth - room)
        let baseWidth = max(base.minimumWidth, base.fittingWidth - excess)
        let uncommittedWidth = max(uncommitted.minimumWidth, min(uncommitted.fittingWidth, room - baseWidth))
        uncommitted.frame = NSRect(x: inset, y: inset, width: uncommittedWidth, height: height)
        let baseX = uncommitted.frame.maxX + DesignTokens.Space.s2
        base.frame = NSRect(x: baseX, y: inset, width: baseWidth, height: height)
    }

    /// A side of the switch: its words, and for "vs" the base in mono and a chevron.
    private final class Segment: Surface {
        var onPress: (() -> Void)?
        var isSelected = false {
            didSet {
                background = isSelected ? Theme.Color.surfacePressed : nil
                let color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
                [title, base].compactMap(\.self).forEach { $0.color = color }
                chevron?.color = color
            }
        }
        private let title: TextLabel
        private let base: TextLabel?
        /// Why the base is what it is, after its name: `(parent)`.
        private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        private let chevron: IconView?

        init(title text: String, base name: String?) {
            title = TextLabel(text, style: DesignTokens.Text.small, color: Theme.Color.textBody)
            base = name.map { TextLabel($0, font: ReviewType.mono12, color: Theme.Color.textBody) }
            chevron =
                name == nil
                ? nil
                : IconView(.chevronDown, size: ReviewMetrics.compareChevron, color: Theme.Color.textBody)
            super.init(cornerRadius: DesignTokens.Radius.sm)
            showsPointingHand = true
            [title, base, chevron].compactMap(\.self).forEach(addSubview)
            note.isHidden = true
            addSubview(note)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        func setBase(_ name: String, note text: String? = nil) {
            base?.stringValue = name
            note.stringValue = text ?? ""
            note.isHidden = text == nil
        }

        private var noteWidth: CGFloat {
            note.isHidden ? 0 : DesignTokens.Space.s6 + note.fittingWidth
        }

        var fittingWidth: CGFloat {
            chrome + (base.map { $0.fittingWidth + noteWidth } ?? title.fittingWidth)
        }

        /// Uncommitted down to `…`; the "vs" side keeps `vs` and the chevron, the base down to `…`.
        var minimumWidth: CGFloat {
            chrome + Self.ellipsisWidth(of: base ?? title)
        }

        /// Everything but the words that shorten: the paddings, and for "vs" its title and chevron.
        private var chrome: CGFloat {
            let left = ReviewMetrics.modeSegmentPadding
            guard base != nil else { return left * 2 }
            return left + title.fittingWidth + DesignTokens.Space.s6 + ReviewMetrics.compareChevron
                + ReviewMetrics.compareBaseRight
        }

        private static func ellipsisWidth(of label: TextLabel) -> CGFloat {
            let attributes: [NSAttributedString.Key: Any] = label.font.map { [.font: $0] } ?? [:]
            return ceil(NSAttributedString(string: "…", attributes: attributes).size().width) + Scale.length(4)
        }

        /// Narrower than it wants to be, the note goes and the words shorten with `…`.
        override func layout() {
            super.layout()
            let room = max(0, bounds.width - chrome)
            var x = ReviewMetrics.modeSegmentPadding
            guard let base, let chevron else {
                place(title, x: x, height: bounds.height, width: min(title.fittingWidth, room))
                return
            }
            place(title, x: x, height: bounds.height, width: title.fittingWidth)
            x += title.fittingWidth
            let baseWidth = min(base.fittingWidth, room)
            place(base, x: x, height: bounds.height, width: baseWidth)
            x += baseWidth
            let showsNote = !note.isHidden && room >= base.fittingWidth + noteWidth
            if showsNote {
                place(note, x: x + DesignTokens.Space.s6, height: bounds.height, width: note.fittingWidth)
            } else {
                note.frame = .zero
            }
            let chevronX = bounds.width - ReviewMetrics.compareBaseRight - ReviewMetrics.compareChevron
            place(chevron, x: chevronX, height: bounds.height)
        }

        override func mouseDown(with event: NSEvent) {
            onPress?()
        }
    }
}

/// `Merge into main… | ▾`: one bordered control, the main action on the left, a menu on the right.
package final class FooterSplitButton: Surface {
    /// The main action: Merge into main….
    package let main: ChromeButton
    /// The `▾` that opens the other choices.
    package let more: ChromeButton
    private let divider = Surface(background: Theme.Color.borderControl)

    init(_ title: String, onMain: @escaping () -> Void, onMore: @escaping (ChromeButton) -> Void) {
        main = ChromeButton(title, style: .plain, onPress: onMain)
        main.textColor = Theme.Color.textPrimary
        more = ChromeButton(icon: .chevronDown, style: .plain)
        more.iconSize = ReviewMetrics.splitChevronIcon
        more.textColor = Theme.Color.textMuted
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.sm)
        more.onPress = { [weak more] in
            guard let more else { return }
            onMore(more)
        }
        addSubview(main)
        addSubview(more)
        addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var fittingSize: NSSize {
        NSSize(
            width: main.intrinsicContentSize.width + ReviewMetrics.splitChevronWidth,
            height: ReviewMetrics.footerButtonHeight
        )
    }

    override package func layout() {
        super.layout()
        let chevron = ReviewMetrics.splitChevronWidth
        main.frame = NSRect(x: 0, y: 0, width: bounds.width - chevron, height: bounds.height)
        divider.frame = NSRect(x: bounds.width - chevron, y: 0, width: 1, height: bounds.height)
        more.frame = NSRect(x: bounds.width - chevron + 1, y: 0, width: chevron - 1, height: bounds.height)
    }
}

/// A text link with a dotted underline: the agent status in the review header.
final class DottedLink: NSView {
    var onPress: (() -> Void)?
    let label: TextLabel

    init(_ text: String = "", font: NSFont, color: RGBA) {
        label = TextLabel(text, font: font, color: color)
        super.init(frame: .zero)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        NSSize(width: label.fittingWidth, height: label.fittingSize.height + DesignTokens.Space.s2)
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 0, width: bounds.width, height: label.fittingSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let line = NSBezierPath()
        let y = bounds.height - 0.5
        line.move(to: NSPoint(x: 0, y: y))
        // Under the text only, a shortened one too.
        line.line(to: NSPoint(x: min(label.fittingWidth, bounds.width) - DesignTokens.Space.s4, y: y))
        line.setLineDash(ReviewMetrics.linkDash, count: ReviewMetrics.linkDash.count, phase: 0)
        line.lineWidth = 1
        label.color.nsColor.setStroke()
        line.stroke()
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func mouseDown(with event: NSEvent) {}
}

/// A dialog body of views stacked top to bottom with their own gaps before each.
///
/// A view that is a ``DialogBody`` with a list of its own gives up height first when the dialog has less
/// than the stack needs, down to its shortest; the rest of the stack stays as it is. When the user makes
/// the dialog taller than the stack needs, the item that ``Item/stretches`` takes the extra.
final class StackBody: FlippedView, DialogBody {
    /// A view of the stack and the gap above it.
    struct Item {
        var view: NSView
        var gapBefore: CGFloat
        /// Left inset inside the body, for hints under a checkbox.
        var indent: CGFloat = 0
        /// Fixed height; `nil` measures the view.
        var height: CGFloat?
        /// Takes the extra height of a dialog made taller than the stack: its list or text area.
        var stretches = false
    }

    private var items: [Item] = []
    private let insets = DialogMetrics.bodyInsets

    init(_ items: [Item] = []) {
        super.init(frame: .zero)
        set(items)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Replaces the stacked views.
    func set(_ items: [Item]) {
        self.items.forEach { $0.view.removeFromSuperview() }
        self.items = items
        items.forEach { addSubview($0.view) }
        needsLayout = true
    }

    var fitsShorterHeight: Bool {
        items.contains { shrinking($0) != nil }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        total(heights(forWidth: width))
    }

    func shortestHeight(forWidth width: CGFloat) -> CGFloat {
        let inner = width - insets.left - insets.right
        return total(
            items.map { item in
                let width = inner - item.indent
                return shrinking(item)?.shortestHeight(forWidth: width) ?? itemHeight(item, width: width)
            }
        )
    }

    override func layout() {
        super.layout()
        let inner = bounds.width - insets.left - insets.right
        var heights = heights(forWidth: bounds.width)
        var excess = total(heights) - bounds.height
        for (index, item) in items.enumerated() where excess > 0 {
            guard let body = shrinking(item) else { continue }
            let shortest = body.shortestHeight(forWidth: inner - item.indent)
            let given = max(shortest, heights[index] - excess)
            excess -= heights[index] - given
            heights[index] = given
        }
        if excess < 0, let index = items.firstIndex(where: \.stretches) { heights[index] -= excess }
        var y = insets.top
        for (index, item) in items.enumerated() {
            if index > 0 { y += item.gapBefore }
            let height = heights[index]
            item.view.frame = NSRect(x: insets.left + item.indent, y: y, width: inner - item.indent, height: height)
            y += height
        }
    }

    /// The heights the items need at `width` of the body.
    private func heights(forWidth width: CGFloat) -> [CGFloat] {
        let inner = width - insets.left - insets.right
        return items.map { itemHeight($0, width: inner - $0.indent) }
    }

    /// The body's height with items of `heights`, gaps and insets.
    private func total(_ heights: [CGFloat]) -> CGFloat {
        let gaps = items.dropFirst().map(\.gapBefore).reduce(0, +)
        return insets.top + heights.reduce(0, +) + gaps + insets.bottom
    }

    /// The item's view when it scrolls a list of its own and so may be given less than it needs.
    private func shrinking(_ item: Item) -> (any DialogBody)? {
        guard item.height == nil, let body = item.view as? any DialogBody, body.fitsShorterHeight else { return nil }
        return body
    }

    private func itemHeight(_ item: Item, width: CGFloat) -> CGFloat {
        if let height = item.height { return height }
        if let label = item.view as? TextLabel { return label.fittingHeight(width: width) }
        if let body = item.view as? any DialogBody { return body.height(forWidth: width) }
        return item.view.fittingSize.height
    }
}

/// A grey box of rows inside a dialog: `background: surface-terminal; border; radius 8`.
///
/// A run of its rows may be a list that scrolls inside the box when the box is given less than it needs.
package final class DialogBox: Surface, DialogBody {
    private var rows: [(NSView, CGFloat)] = []
    private let padding: NSEdgeInsets
    /// The rows that scroll, and how many of them stay in sight however short the box.
    private var list: (rows: Range<Int>, shortest: Int)?
    private let listScroll = ChromeScrollView()
    private let listDocument = FlippedView()

    init(padding: NSEdgeInsets) {
        self.padding = padding
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.md
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Replaces the rows; each has its own height.
    ///
    /// - Parameters:
    ///   - rows: The rows top to bottom with their heights.
    ///   - list: The rows that scroll when the box is short, with the count that stays in sight; `nil`
    ///     keeps every row in place and the box as tall as they are.
    func set(_ rows: [(NSView, CGFloat)], list: (rows: Range<Int>, shortest: Int)? = nil) {
        self.rows.forEach { $0.0.removeFromSuperview() }
        self.rows = rows
        self.list = list
        for (index, row) in rows.enumerated() {
            if list?.rows.contains(index) == true { listDocument.addSubview(row.0) } else { addSubview(row.0) }
        }
        if list != nil, listScroll.superview == nil {
            listScroll.drawsBackground = false
            listScroll.hasVerticalScroller = true
            listScroll.hasHorizontalScroller = false
            listScroll.documentView = listDocument
            // The scroller lies at the box's edge. The box's padding is narrower than its strip, so the rows
            // also make room for it once they scroll.
            listScroll.clipInsets = NSEdgeInsets(top: 0, left: padding.left, bottom: 0, right: padding.right)
            listScroll.scrollerRoom = .whileScrolling
            addSubview(listScroll)
        }
        listScroll.isHidden = list == nil
        needsLayout = true
    }

    package var fitsShorterHeight: Bool { list != nil }

    package func height(forWidth width: CGFloat) -> CGFloat {
        padding.top + rows.map(\.1).reduce(0, +) + padding.bottom
    }

    package func shortestHeight(forWidth width: CGFloat) -> CGFloat {
        guard let list else { return height(forWidth: width) }
        let hidden = rows[list.rows].dropFirst(list.shortest).map(\.1).reduce(0, +)
        return height(forWidth: width) - hidden
    }

    override package func layout() {
        super.layout()
        let width = bounds.width - padding.left - padding.right
        guard let list else {
            var y = padding.top
            for (view, height) in rows {
                view.frame = NSRect(x: padding.left, y: y, width: width, height: height)
                y += height
            }
            return
        }
        let listed = rows[list.rows].map(\.1).reduce(0, +)
        let shown = max(0, min(listed, listed - (height(forWidth: bounds.width) - bounds.height)))
        var y = padding.top
        for (view, height) in rows[..<list.rows.lowerBound] {
            view.frame = NSRect(x: padding.left, y: y, width: width, height: height)
            y += height
        }
        listScroll.frame = NSRect(x: 0, y: y, width: bounds.width, height: shown)
        // The height first: it decides whether the rows make room for the scroller.
        listDocument.setFrameSize(NSSize(width: listDocument.frame.width, height: listed))
        listScroll.tile()
        let rowWidth = listScroll.contentSize.width
        listDocument.frame = NSRect(x: 0, y: 0, width: rowWidth, height: listed)
        var rowTop: CGFloat = 0
        for (view, height) in rows[list.rows] {
            view.frame = NSRect(x: 0, y: rowTop, width: rowWidth, height: height)
            rowTop += height
        }
        let clip = listScroll.contentView
        let origin = clip.constrainBoundsRect(clip.bounds).origin
        if origin != clip.bounds.origin {
            clip.scroll(to: origin)
            listScroll.reflectScrolledClipView(clip)
        }
        y += shown
        for (view, height) in rows[list.rows.upperBound...] {
            view.frame = NSRect(x: padding.left, y: y, width: width, height: height)
            y += height
        }
    }
}

/// A row of a dialog box: views placed left to right, one of them stretching.
final class BoxRow: FlippedView {
    struct Part {
        var view: NSView
        /// Fixed width; `nil` uses the view's fitting width.
        var width: CGFloat?
        /// Takes the space left.
        var stretches = false
        var gapBefore: CGFloat = DesignTokens.Space.s8
    }

    private let parts: [Part]

    init(_ parts: [Part]) {
        self.parts = parts
        super.init(frame: .zero)
        parts.forEach { addSubview($0.view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let fixed = parts.enumerated().reduce(CGFloat(0)) { sum, element in
            let (index, part) = element
            let gap = index == 0 ? 0 : part.gapBefore
            return sum + gap + (part.stretches ? 0 : width(of: part))
        }
        let stretch = max(0, bounds.width - fixed)
        var x: CGFloat = 0
        for (index, part) in parts.enumerated() {
            if index > 0 { x += part.gapBefore }
            let width = part.stretches ? stretch : width(of: part)
            if let button = part.view as? ChromeButton {
                let height = min(bounds.height, button.frame.height > 0 ? button.frame.height : bounds.height)
                button.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
            } else {
                place(part.view, x: x, height: bounds.height, width: width)
            }
            x += width
        }
    }

    private func width(of part: Part) -> CGFloat {
        if let width = part.width { return width }
        if let label = part.view as? TextLabel { return label.fittingWidth }
        if let button = part.view as? ChromeButton { return button.intrinsicContentSize.width }
        return part.view.fittingSize.width
    }
}
