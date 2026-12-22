import AppKit
import DrakkarCore

package protocol MenuRowContent: NSView {
    func show(isLit: Bool)
}

/// One clickable row of a menu.
final class MenuRowView: Surface {
    let item: MenuItem
    /// Where the item sits in the menu's entries.
    let entryIndex: Int
    var onHover: (() -> Void)?
    /// Called on a click, with whether ⇧ was held.
    var onPick: ((Bool) -> Void)?
    /// Called after a click on the row's star toggled it.
    var onStarToggle: (() -> Void)?
    var isHighlighted = false {
        didSet {
            background = isLit ? Theme.Color.surfaceSelected : nil
            subtitle?.color = isLit ? Theme.Color.textBody : Theme.Color.textMuted
            showStar()
            content?.show(isLit: isLit)
        }
    }
    /// Whether the row shows the selected fill: only while highlighted, under the pointer or the keys; a
    /// choice's current value has its ✓ instead.
    var isLit: Bool { isHighlighted }
    private let disclosure: IconView?
    private let iconView: NSView?
    private let title: TextLabel
    private let titleDot: StatusDotView?
    private let statusWord: TextLabel?
    private let statusDot: StatusDotView?
    private let detail: TextLabel?
    private let note: TextLabel?
    private let tagView: MenuTagView?
    private let more: TextLabel?
    private let tick: TextLabel?
    private let subtitle: TextLabel?
    private let content: (any MenuRowContent)?
    /// The tooltip over the star.
    private var starTip = ""
    private var starTipTag: NSView.ToolTipTag?

    init(item: MenuItem, entryIndex: Int) {
        self.item = item
        self.entryIndex = entryIndex
        // A disabled row is one colour from icon to shortcut, so it reads as one thing that cannot run.
        let disabled = item.isEnabled ? nil : item.disabledColor ?? Theme.Color.textDisabled
        disclosure =
            item.nesting.showsDisclosure
            ? IconView(
                item.nesting.isCollapsed ? .chevronRight : .chevronDown,
                size: MenuMetrics.icon,
                color: disabled ?? Theme.Color.textMuted
            )
            : nil
        let foreground =
            disabled ?? (item.isDestructive ? Theme.Color.statusError : item.titleLook.color ?? Theme.Color.textPrimary)
        let iconColor = disabled ?? (item.isDestructive ? Theme.Color.statusError : item.iconColor)
        if let makeLeading = item.makeLeading {
            iconView = makeLeading()
        } else if let icon = item.icon {
            iconView = IconView(icon, size: MenuMetrics.icon, color: iconColor)
        } else if let glyph = item.glyph {
            let label = TextLabel(marked: glyph, font: Typography.glyph, color: iconColor)
            label.alignment = .center
            iconView = label
        } else {
            iconView = nil
        }
        let font: NSFont =
            item.titleLook.isMono
            ? Typography.monoRow
            : (item.titleLook.isGroup
                ? DesignTokens.Text.bodySemibold.nsFont : DesignTokens.Text.body.nsFont)
        title = TextLabel(item.title, font: font, color: foreground)
        if let count = item.titleCount {
            let text = NSMutableAttributedString(
                string: item.title + " ",
                attributes: [.font: font, .foregroundColor: foreground.nsColor]
            )
            text.append(
                NSAttributedString(
                    string: count.text,
                    attributes: [
                        .font: DesignTokens.Text.monoSmall.nsFont,
                        .foregroundColor: (disabled ?? count.color).nsColor,
                    ]
                )
            )
            title.attributedStringValue = text
        } else if let match = item.titleLook.match {
            let text = NSMutableAttributedString(
                string: item.title,
                attributes: [.font: font, .foregroundColor: foreground.nsColor]
            )
            text.addAttribute(
                .backgroundColor,
                value: Theme.Color.searchMatch.nsColor,
                range: NSRange(match, in: item.title)
            )
            title.attributedStringValue = text
        }
        titleDot = item.titleDot.map { StatusDotView($0, diameter: Metrics.dotMedium) }
        let quiet = disabled ?? Theme.Color.textMuted
        statusWord = item.status?.word.map { TextLabel($0, style: DesignTokens.Text.small, color: quiet) }
        statusDot = item.status.map { StatusDotView($0.dot, diameter: Metrics.dotMedium) }
        detail = item.detail.map {
            TextLabel(
                $0,
                style: item.monoDetail ? DesignTokens.Text.monoSmall : DesignTokens.Text.caption,
                color: quiet
            )
        }
        let noteText = item.key ?? item.note
        note = noteText.map {
            TextLabel(
                $0,
                style: DesignTokens.Text.monoSmall,
                color: item.key != nil ? quiet : disabled ?? item.noteColor
            )
        }
        if item.key == nil, disabled == nil, let runs = item.noteRuns { note?.attributedStringValue = runs }
        tagView = item.tag.map { MenuTagView($0, color: disabled ?? Theme.Color.textMuted) }
        more =
            item.showsMore
            ? TextLabel("›", style: DesignTokens.Text.body, color: disabled ?? Theme.Color.textMuted) : nil
        subtitle = item.subtitle.map {
            TextLabel($0, style: DesignTokens.Text.caption, color: disabled ?? Theme.Color.textMuted)
        }
        tick = item.tick.map { MenuTick.label($0, color: disabled ?? Theme.Color.textBody) }
        content = item.makeContent?()
        super.init(cornerRadius: DesignTokens.Radius.sm)
        toolTip = item.hint
        let columns: [NSView?] =
            content.map { [tick, $0] }
            ?? [
                disclosure, iconView, title, titleDot, statusWord, statusDot, detail, note, tagView, more, tick,
                subtitle,
            ]
        columns.compactMap(\.self).forEach(addSubview)
        background = isLit ? Theme.Color.surfaceSelected : nil
        showsPointingHand = item.isEnabled
        showStar()
    }

    /// The icon column of a row with a star: its star or current-branch tag, or the star offered under
    /// the pointer; otherwise the item's icon.
    func showStar() {
        guard let star = item.star, let icon = iconView as? IconView else { return }
        let isOn = star.isOn()
        let accent = item.isEnabled ? Theme.Color.accentText : Theme.Color.textDisabled
        icon.fill = nil
        switch MenuStar.mark(isOn: isOn, isCurrent: star.isCurrent, offers: isHighlighted && item.isEnabled) {
        case .icon:
            icon.icon = item.icon ?? .star
            icon.color = item.isEnabled ? item.iconColor : Theme.Color.textDisabled
        case .offer:
            icon.icon = .star
            icon.color = Theme.Color.textBody
        case .starred:
            icon.icon = .star
            icon.color = accent
            icon.fill = accent
        case .current:
            icon.icon = .currentBranch
            icon.color = accent
        case .currentStarred:
            icon.icon = .currentBranchFavourite
            icon.color = accent
        }
        starTip = isOn ? "Remove from favourites" : "Add to favourites"
    }

    /// Where a click toggles the star: the icon column, a little wider, the row's full height.
    private var starArea: NSRect? {
        guard item.star != nil, item.isEnabled, let iconView else { return nil }
        let slack = DesignTokens.Space.s4
        return NSRect(
            x: iconView.frame.minX - slack,
            y: 0,
            width: iconView.frame.width + slack * 2,
            height: bounds.height
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The height of the row of `item`: taller with a second line.
    static func height(of item: MenuItem) -> CGFloat {
        item.subtitle == nil ? Metrics.menuRowHeight : MenuMetrics.twoLineRowHeight
    }

    override func layout() {
        super.layout()
        if let content { layOut(content) } else { layOutColumns() }
    }

    private func layOut(_ content: any MenuRowContent) {
        if let tick { place(tick, x: MenuTick.left, height: bounds.height, width: MenuTick.column) }
        content.frame = bounds
        // The content sets its tooltip in its layout, and the pointer is over the row, not over it.
        content.layoutSubtreeIfNeeded()
        toolTip = content.toolTip ?? item.hint
    }

    private func layOutColumns() {
        // A row with a second line keeps the rest on the title's line at its top.
        let top = subtitle == nil ? 0 : MenuMetrics.twoLineTop
        let height = subtitle == nil ? bounds.height : MenuMetrics.twoLineTitle
        var x = DesignTokens.Space.s8 + item.nesting.indent
        if let tick {
            place(tick, x: x, top: top, height: height, width: MenuTick.column)
            x += MenuTick.column + DesignTokens.Space.s8
        }
        if let disclosure {
            let side = MenuMetrics.iconColumn
            disclosure.frame = NSRect(x: x, y: top + (height - side) / 2, width: side, height: side)
            x += side + (iconView == nil ? DesignTokens.Space.s8 : MenuMetrics.disclosureGap)
        }
        if let iconView {
            let side = MenuMetrics.iconColumn
            iconView.frame = NSRect(x: x, y: top + (height - side) / 2, width: side, height: side)
            if let label = iconView as? TextLabel {
                let labelHeight = label.fittingSize.height
                label.frame = NSRect(x: x, y: top + (height - labelHeight) / 2, width: side, height: labelHeight)
            }
        }
        if iconView != nil { x += MenuMetrics.iconColumn + DesignTokens.Space.s8 }
        var right = bounds.width - DesignTokens.Space.s8
        if let more {
            place(more, x: right - MenuMetrics.moreColumn, top: top, height: height, width: MenuMetrics.moreColumn)
            right -= MenuMetrics.moreColumn + DesignTokens.Space.s8
        }
        right = layoutStatus(right: right, top: top, height: height)
        if let note {
            // A long note gives way to a title up to half the row: `Delete  checked out in a wor…`, not `De…`.
            let titleRoom = max(MenuMetrics.titleReserve, min(title.fittingWidth, (right - x) / 2))
            let width = min(note.fittingWidth, max(0, right - x - titleRoom - DesignTokens.Space.s8))
            place(note, x: right - width, top: top, height: height, width: width)
            right -= width + DesignTokens.Space.s8
        }
        if let tagView {
            let width = tagView.fittingSize.width
            tagView.frame = NSRect(
                x: right - width,
                y: top + ((height - MenuMetrics.tagHeight) / 2).rounded(),
                width: width,
                height: MenuMetrics.tagHeight
            )
            right -= width + DesignTokens.Space.s8
        }
        layoutTitle(from: x, to: right, top: top, height: height)
        if let subtitle {
            let width = max(0, bounds.width - DesignTokens.Space.s8 - x)
            subtitle.frame = NSRect(
                x: x,
                y: top + height + MenuMetrics.twoLineGap,
                width: width,
                height: MenuMetrics.twoLineSubtitle
            )
        }
        if let starTipTag { removeToolTip(starTipTag) }
        starTipTag = starArea.map { addToolTip($0, owner: self, userData: nil) }
    }

    /// Lays out the status at the far right, its word before its dot.
    ///
    /// - Returns: Where the room left of it ends.
    private func layoutStatus(right: CGFloat, top: CGFloat, height: CGFloat) -> CGFloat {
        guard let statusDot else { return right }
        let side = Metrics.dotMedium
        statusDot.frame = NSRect(x: right - side, y: top + (height - side) / 2, width: side, height: side)
        let left = right - side - DesignTokens.Space.s6
        guard let statusWord else { return left - DesignTokens.Space.s2 }
        let width = statusWord.fittingWidth
        place(statusWord, x: left - width, top: top, height: height, width: width)
        return left - width - DesignTokens.Space.s8
    }

    /// The title, then its dot and detail right after it; a long title gives way to them.
    private func layoutTitle(from start: CGFloat, to right: CGFloat, top: CGFloat, height: CGFloat) {
        let gap = DesignTokens.Space.s8
        let dotRoom = titleDot == nil ? 0 : gap + Metrics.dotMedium
        let detailRoom = detail.map { gap + $0.fittingWidth } ?? 0
        guard dotRoom + detailRoom > 0 else {
            place(title, x: start, top: top, height: height, width: max(0, right - start))
            return
        }
        let titleWidth = min(title.fittingWidth, max(0, right - start - dotRoom - detailRoom))
        place(title, x: start, top: top, height: height, width: titleWidth)
        var x = start + titleWidth
        if let titleDot {
            x += gap
            titleDot.frame = NSRect(
                x: x,
                y: top + (height - Metrics.dotMedium) / 2,
                width: Metrics.dotMedium,
                height: Metrics.dotMedium
            )
            x += Metrics.dotMedium
        }
        if let detail {
            x += gap
            place(detail, x: x, top: top, height: height, width: min(detail.fittingWidth, max(0, right - x)))
        }
    }

    override func updateTrackingAreas() {
        resetTrackingArea([.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect])
        super.updateTrackingAreas()
    }

    // The click catcher under the menu shows the arrow over the whole window, and overlapping cursor
    // rects leave the winner undefined; a cursor update goes to the view on top, which is the row.
    override func cursorUpdate(with event: NSEvent) {
        (item.isEnabled ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseEntered(with event: NSEvent) {
        if item.isEnabled { onHover?() }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        if let star = item.star, starArea?.contains(point) == true {
            star.toggle()
            onStarToggle?()
            return
        }
        onPick?(event.modifierFlags.contains(.shift))
    }

    override func mouseDown(with event: NSEvent) {}

    // A submenu's window never becomes key: its rows take the first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .menuItem }

    override func accessibilityLabel() -> String? { item.title }

    override func isAccessibilityEnabled() -> Bool { item.isEnabled }

    /// The current tab or branch of a list, which the menu shows highlighted as it opens, or a ticked row.
    override func isAccessibilitySelected() -> Bool { item.isCurrent || item.tick == true }

    /// Picks the item as a click without ⇧ does.
    override func accessibilityPerformPress() -> Bool {
        guard item.isEnabled, let onPick else { return false }
        onPick(false)
        return true
    }
}

extension MenuRowView: NSViewToolTipOwner {
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        starTip
    }
}

/// The grey tag of a menu row (``MenuItem/tag``).
private final class MenuTagView: Surface {
    private let label: TextLabel

    init(_ text: String, color: RGBA) {
        label = TextLabel(text, style: DesignTokens.Text.caption, color: color)
        super.init(background: Theme.Color.borderDivider, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: label.fittingWidth + MenuMetrics.tagPadding * 2, height: MenuMetrics.tagHeight)
    }

    override func layout() {
        super.layout()
        place(label, x: MenuMetrics.tagPadding, height: bounds.height, width: label.fittingWidth)
    }
}
