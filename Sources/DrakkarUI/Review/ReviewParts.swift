import AppKit
import DrakkarCore
import DrakkarModel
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

    /// Appends a run; agent marks in it are drawn.
    @discardableResult
    func add(_ text: String, _ font: NSFont, _ color: RGBA) -> RichText {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.nsColor]
        if let paragraph { attributes[.paragraphStyle] = paragraph }
        value.append(NSAttributedString(string: text, attributes: attributes).drawingAgentMarks())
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

/// `[ Uncommitted | feature/payments vs main ▾ ]` in the review header: what the changes are compared with; while
/// Review shows a commit, its chip `◦ a41c9e2 ×` in the same track instead.
package final class ReviewCompareSwitch: Surface {
    /// Uncommitted was pressed.
    var onUncommitted: (() -> Void)?
    /// The "vs" side was pressed; it opens the base list when already on, from the segment given.
    var onBase: ((NSView) -> Void)?
    /// The × of the commit chip was pressed.
    var onCloseCommit: (() -> Void)? {
        get { commit.onClose }
        set { commit.onClose = newValue }
    }
    private let uncommitted = Segment(title: "Uncommitted", compares: false)
    private let base = Segment(title: " vs ", compares: true)
    private let commit = ReviewCommitChip()

    init() {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: SegmentedControl.Size.medium.border,
            cornerRadius: SegmentedControl.Size.medium.radius
        )
        uncommitted.onPress = { [weak self] in self?.onUncommitted?() }
        base.onPress = { [weak self] in
            guard let self else { return }
            self.onBase?(self.base)
        }
        commit.isHidden = true
        addSubview(uncommitted)
        addSubview(base)
        addSubview(commit)
    }

    /// Shows the chip of `shown` in place of the two sides; `parent` is the one a merge is shown against, `nil`
    /// for the first.
    func showCommit(_ shown: Commit, against parent: String? = nil) {
        commit.show(shown, against: parent)
        commit.isHidden = false
        uncommitted.isHidden = true
        base.isHidden = true
        needsLayout = true
    }

    /// True while the chip of a commit stands in place of the two sides.
    private var showsCommit: Bool {
        !commit.isHidden
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Presses the "vs" side, as a click does: the harness opens the base list with it.
    package func pressBase() {
        onBase?(base)
    }

    /// What the "vs" side says, `feature/payments vs main`, as the window reads it.
    package var baseText: String {
        base.text
    }

    /// Shows which side is on and what the "vs" side compares: `feature/payments vs main ▾`.
    ///
    /// - Parameters:
    ///   - comparison: The side that is on.
    ///   - label: The branch, the base and whether ▾ opens the base list.
    func show(_ comparison: ReviewComparison, label: ReviewCompareLabel) {
        commit.isHidden = true
        uncommitted.isHidden = false
        base.isHidden = false
        uncommitted.isSelected = comparison == .uncommitted
        base.isSelected = comparison == .sinceBase
        base.setCompared(branch: label.branch, base: label.base, note: label.note, opensList: label.opensBaseList)
        base.toolTip = label.hint
        needsLayout = true
    }

    override package var fittingSize: NSSize {
        let inset = SegmentedControl.Size.medium.edge
        let sides = uncommitted.fittingWidth + DesignTokens.Space.s2 + base.fittingWidth
        let width = (showsCommit ? commit.fittingWidth : sides) + inset * 2
        return NSSize(width: width, height: SegmentedControl.Size.medium.segmentHeight + inset * 2)
    }

    /// The width of the switch with the branch of the "vs" side down to a few characters at each end and the
    /// rest whole: how far it shortens before the header's links go.
    package var branchShortenedWidth: CGFloat {
        showsCommit ? fittingSize.width : fittingSize.width - base.branchSlack
    }

    /// The narrowest the switch gets in a narrow header: both sides stay, their words down to `…` but the
    /// branch, which keeps a few characters at each end; the commit chip stays whole.
    package var minimumWidth: CGFloat {
        let inset = SegmentedControl.Size.medium.edge
        guard !showsCommit else { return commit.fittingWidth + inset * 2 }
        return uncommitted.minimumWidth + DesignTokens.Space.s2 + base.minimumWidth + inset * 2
    }

    /// Narrower than it wants to be, the "vs" side gives up room first, then Uncommitted.
    override package func layout() {
        super.layout()
        let inset = SegmentedControl.Size.medium.edge
        let height = SegmentedControl.Size.medium.segmentHeight
        if showsCommit {
            commit.frame = NSRect(x: inset, y: inset, width: max(0, bounds.width - inset * 2), height: height)
            return
        }
        let room = bounds.width - inset * 2 - DesignTokens.Space.s2
        let excess = max(0, uncommitted.fittingWidth + base.fittingWidth - room)
        let baseWidth = max(base.minimumWidth, base.fittingWidth - excess)
        let uncommittedWidth = max(uncommitted.minimumWidth, min(uncommitted.fittingWidth, room - baseWidth))
        uncommitted.frame = NSRect(x: inset, y: inset, width: uncommittedWidth, height: height)
        let baseX = uncommitted.frame.maxX + DesignTokens.Space.s2
        base.frame = NSRect(x: baseX, y: inset, width: baseWidth, height: height)
    }

    /// A side of the switch: its words; for "vs" the branch and the base in mono around them, and a chevron when it
    /// opens the base list.
    private final class Segment: Surface {
        var onPress: (() -> Void)?
        var isSelected = false {
            didSet {
                background = isSelected ? Theme.Color.surfacePressed : nil
                let color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
                [title, branch, base].compactMap(\.self).forEach { $0.color = color }
                chevron?.color = color
            }
        }
        private let title: TextLabel
        /// The branch of the copy, before the title: it shortens first, in the middle.
        private let branch: TextLabel?
        private let base: TextLabel?
        /// Why the base is what it is, after its name: `(parent)`.
        private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        private let chevron: IconView?

        init(title text: String, compares: Bool) {
            title = TextLabel(text, font: SegmentedControl.Size.medium.font, color: Theme.Color.textBody)
            branch = compares ? TextLabel("", font: ReviewType.mono12, color: Theme.Color.textBody) : nil
            base = compares ? TextLabel("", font: ReviewType.mono12, color: Theme.Color.textBody) : nil
            chevron =
                compares
                ? IconView(.chevronDown, size: ReviewMetrics.compareChevron, color: Theme.Color.textBody) : nil
            super.init(cornerRadius: SegmentedControl.Size.medium.segmentRadius)
            branch?.lineBreakMode = .byTruncatingMiddle
            showsPointingHand = true
            [branch, title, base, chevron].compactMap(\.self).forEach(addSubview)
            note.isHidden = true
            addSubview(note)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        /// The words of the side as one line: `feature/payments vs main (parent)`.
        var text: String {
            guard let branch, let base else { return title.stringValue }
            let note = self.note.isHidden ? "" : " " + self.note.stringValue
            return branch.stringValue + title.stringValue + base.stringValue + note
        }

        func setCompared(branch name: String, base baseName: String, note text: String?, opensList: Bool) {
            branch?.stringValue = name
            base?.stringValue = baseName
            note.stringValue = text ?? ""
            note.isHidden = text == nil
            chevron?.isHidden = !opensList
        }

        private var noteWidth: CGFloat {
            note.isHidden ? 0 : DesignTokens.Space.s6 + note.fittingWidth
        }

        private var showsChevron: Bool {
            chevron.map { !$0.isHidden } ?? false
        }

        var fittingWidth: CGFloat {
            guard let branch, let base else { return chrome + title.fittingWidth }
            return chrome + branch.fittingWidth + base.fittingWidth + noteWidth
        }

        /// What the branch gives up down to its least.
        var branchSlack: CGFloat {
            branch.map { max(0, $0.fittingWidth - Self.leastWidth(of: $0)) } ?? 0
        }

        /// Uncommitted down to `…`; the "vs" side keeps `vs` and the chevron, the branch its least and the base
        /// down to `…`.
        var minimumWidth: CGFloat {
            guard let branch, let base else { return chrome + Self.ellipsisWidth(of: title) }
            return chrome + Self.leastWidth(of: branch) + Self.ellipsisWidth(of: base)
        }

        /// Characters the branch keeps at each end however narrow the header: `feat…ents`; a name of up to
        /// twice as many stays whole.
        private static let branchKept = 4

        /// The narrowest the branch gets: a few characters at each end, so it is still told apart.
        private static func leastWidth(of branch: TextLabel) -> CGFloat {
            max(ellipsisWidth(of: branch), branch.middleShortenedWidth(keeping: branchKept))
        }

        /// Everything but the words that shorten: the paddings, and for "vs" its title and chevron.
        private var chrome: CGFloat {
            let left = SegmentedControl.Size.medium.segmentPadding
            guard base != nil else { return left * 2 }
            let chevron = showsChevron ? DesignTokens.Space.s6 + ReviewMetrics.compareChevron : 0
            return left + title.fittingWidth + chevron + ReviewMetrics.compareBaseRight
        }

        private static func ellipsisWidth(of label: TextLabel) -> CGFloat {
            let attributes: [NSAttributedString.Key: Any] = label.font.map { [.font: $0] } ?? [:]
            return ceil(NSAttributedString(string: "…", attributes: attributes).size().width) + DesignTokens.Space.s4
        }

        /// Narrower than it wants to be, the note goes, the branch shortens in the middle, then the base at its end.
        override func layout() {
            super.layout()
            let room = max(0, bounds.width - chrome)
            var x = SegmentedControl.Size.medium.segmentPadding
            guard let branch, let base, let chevron else {
                place(title, x: x, height: bounds.height, width: min(title.fittingWidth, room))
                return
            }
            let showsNote = !note.isHidden && room >= branch.fittingWidth + base.fittingWidth + noteWidth
            let words = room - (showsNote ? noteWidth : 0)
            let branchLeast = Self.leastWidth(of: branch)
            let baseWidth = min(base.fittingWidth, max(Self.ellipsisWidth(of: base), words - branchLeast))
            let branchWidth = min(branch.fittingWidth, max(branchLeast, words - baseWidth))
            place(branch, x: x, height: bounds.height, width: branchWidth)
            x += branchWidth
            place(title, x: x, height: bounds.height, width: title.fittingWidth)
            x += title.fittingWidth
            place(base, x: x, height: bounds.height, width: baseWidth)
            x += baseWidth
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

/// `Merge into main… | ▾`: one bordered control, the main action on the left, a menu on the right; the `▾` stays lit
/// while its menu is open, so the menu shows where it came from.
package final class FooterSplitButton: Surface {
    /// The main action: Merge into main….
    package let main: ChromeButton
    /// The `▾` that opens the other choices.
    package let more: ChromeButton
    private let divider = Surface(background: Theme.Color.borderControl)

    init(_ title: String, onMain: @escaping () -> Void, onMore: @escaping (ChromeButton) -> Void) {
        main = ChromeButton(title, style: .plain, onPress: onMain)
        main.textColor = Theme.Color.textPrimary
        more = ChromeButton(icon: .chevronDown, style: .toolbar)
        more.iconSize = ReviewMetrics.splitChevronIcon
        more.joinedSide = .leading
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
        // Inside the border, so the lit fill keeps the control's outline.
        let border: CGFloat = 1
        more.frame = NSRect(
            x: bounds.width - chevron + border,
            y: border,
            width: chevron - border * 2,
            height: bounds.height - border * 2
        )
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
        line.lineWidth = Metrics.borderWidth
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
