import AppKit
import DrakkarCore

/// Sizes of an empty state, AppKit and SwiftUI alike: icon 40, 8, title 15/600, 8, text 13 in a column up to 460, 8,
/// buttons 18 apart.
package enum EmptyStateMetrics {
    /// `width: 460px; max-width: 100%`, with room around it in narrow areas.
    static let contentWidth = Scale.length(460)
    static let sideRoom = Scale.length(48)
    /// The grey icon over the title, as on the empty Inbox, and the gap under it.
    static let icon: CGFloat = 40
    static let iconGap = DesignTokens.Space.s8
    /// Gaps under the glyph, title, message and detail.
    static let glyphGap: CGFloat = DesignTokens.Space.s14
    static let titleHeight: CGFloat = DesignTokens.Size.s20
    static let textGap: CGFloat = DesignTokens.Space.s8
    static let detailGap: CGFloat = DesignTokens.Space.s18
    /// Gap between the actions: `gap: 8px 18px`.
    static let actionGap: CGFloat = DesignTokens.Space.s18
    /// The quiet line of an area still being read: icon 22, `gap: 10px`.
    static let loadingIcon: CGFloat = 22
    static let loadingGap: CGFloat = DesignTokens.Space.s10
}

/// A message in the middle of an empty area: glyph or icon, title with a status dot, muted text and actions, the main
/// action last, on the right.
///
/// Used for an agent's program not found and for areas with nothing to show yet; ``init(loading:icon:)`` is the
/// quiet line of an area still being read.
package final class EmptyStateView: FlippedView {
    private let glyph: TextLabel?
    private let icon: IconView?
    private let iconSide: CGFloat
    private let iconGap: CGFloat
    private let dot: StatusDotView?
    private let title: TextLabel
    private let titleHeight: CGFloat
    private let message: TextLabel?
    private let detail: TextLabel?
    private let actions: [NSView]
    /// The widest the text column gets; `nil` for the usual width.
    private let messageWidth: CGFloat?
    /// Whether the title, its dot and icon show: without them the message alone sits in the middle.
    package var showsTitle = true {
        didSet {
            guard showsTitle != oldValue else { return }
            title.isHidden = !showsTitle
            dot?.isHidden = !showsTitle
            icon?.isHidden = !showsTitle
            needsLayout = true
        }
    }

    private struct Block {
        let view: NSView
        let height: CGFloat
        let gap: CGFloat
    }

    /// Creates the message.
    ///
    /// - Parameters:
    ///   - glyph: Large glyph on top, such as `✻`, and its colour.
    ///   - icon: Grey icon on top, as on the empty Inbox.
    ///   - dot: Status dot before the title.
    ///   - title: The headline.
    ///   - message: Explanation in muted text.
    ///   - detail: A mono line, such as the command that was run.
    ///   - actions: Buttons and links in one row, the main one last.
    ///   - messageFont: Font of the message.
    ///   - messageWidth: The widest the text column gets, narrower than the usual one.
    package init(
        glyph: (String, RGBA)? = nil,
        icon: Icon? = nil,
        dot: DotStyle? = nil,
        title: String,
        message: String? = nil,
        detail: String? = nil,
        actions: [NSView] = [],
        messageFont: NSFont = DesignTokens.Text.body.nsFont,
        messageWidth: CGFloat? = nil
    ) {
        self.glyph = glyph.map { TextLabel(marked: $0.0, font: Typography.bigGlyph, color: $0.1) }
        self.icon = icon.map { IconView($0, size: EmptyStateMetrics.icon, color: Theme.Color.borderControl) }
        iconSide = EmptyStateMetrics.icon
        iconGap = EmptyStateMetrics.iconGap
        self.dot = dot.map { StatusDotView($0, diameter: Metrics.dotLarge) }
        self.title = TextLabel(title, style: DesignTokens.Text.title, color: Theme.Color.textPrimary).wraps()
        titleHeight = EmptyStateMetrics.titleHeight
        self.message = message.map { TextLabel($0, font: messageFont, color: Theme.Color.textMuted).wraps() }
        self.messageWidth = messageWidth
        self.detail = detail.map {
            TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted).wraps()
        }
        self.actions = actions
        super.init(frame: .zero)
        [self.glyph, self.icon, self.dot, self.title, self.message, self.detail].compactMap(\.self).forEach(addSubview)
        actions.forEach(addSubview)
        self.title.alignment = .center
        self.message?.alignment = .center
        self.detail?.alignment = .center
    }

    /// Creates the quiet line of an area still being read, such as `Reading the transcript…`: `icon` over `title`,
    /// both muted, in body text — loading is no news; `message`, if any, under them.
    package init(loading title: String, icon: Icon, message: String? = nil) {
        glyph = nil
        self.icon = IconView(icon, size: EmptyStateMetrics.loadingIcon, color: Theme.Color.textMuted)
        iconSide = EmptyStateMetrics.loadingIcon
        iconGap = EmptyStateMetrics.loadingGap
        dot = nil
        self.title = TextLabel(title, style: DesignTokens.Text.body, color: Theme.Color.textMuted)
        titleHeight = CGFloat(DesignTokens.Text.body.lineHeight)
        self.message = message.map {
            TextLabel($0, style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps()
        }
        detail = nil
        actions = []
        messageWidth = nil
        super.init(frame: .zero)
        [self.icon, self.title, self.message].compactMap(\.self).forEach(addSubview)
        self.title.alignment = .center
        self.message?.alignment = .center
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Replaces the title with `text`, such as one with the searched text in code type; centred here.
    package func showTitle(_ text: NSAttributedString) {
        title.attributedStringValue = Self.centred(text)
        needsLayout = true
    }

    /// Replaces the message with `text`, such as one with a key in mono; centred here.
    package func showMessage(_ text: NSAttributedString) {
        message?.attributedStringValue = Self.centred(text)
        needsLayout = true
    }

    /// The height of the block at `width`, for an area that takes the height of what it holds.
    package func fittingHeight(width: CGFloat) -> CGFloat {
        let column = columnWidth(in: width)
        let blocks = blocks(column: column)
        let actionsHeight: CGFloat = actions.isEmpty ? 0 : Metrics.dialogButtonHeight
        let trailingGap = actions.isEmpty ? blocks.last?.gap ?? 0 : 0
        return blocks.reduce(0) { $0 + $1.height + $1.gap } + actionsHeight - trailingGap
    }

    private static func centred(_ text: NSAttributedString) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let centred = NSMutableAttributedString(attributedString: text)
        centred.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: centred.length))
        return centred
    }

    private func columnWidth(in width: CGFloat) -> CGFloat {
        max(0, min(messageWidth ?? EmptyStateMetrics.contentWidth, width - EmptyStateMetrics.sideRoom))
    }

    private var dotWidth: CGFloat { dot == nil ? 0 : Metrics.dotLarge + DesignTokens.Space.s8 }

    private func titleWidth(column: CGFloat) -> CGFloat {
        min(title.fittingWidth, max(0, column - dotWidth))
    }

    /// One line while the title fits the column, else as many as it wraps to.
    private func titleBlockHeight(column: CGFloat) -> CGFloat {
        let room = max(0, column - dotWidth)
        guard title.fittingWidth > room else { return titleHeight }
        return max(titleHeight, title.fittingHeight(width: room))
    }

    private func blocks(column: CGFloat) -> [Block] {
        typealias Dims = EmptyStateMetrics
        var blocks: [Block] = []
        if let glyph { blocks.append(Block(view: glyph, height: glyph.fittingSize.height, gap: Dims.glyphGap)) }
        if let icon, showsTitle { blocks.append(Block(view: icon, height: iconSide, gap: iconGap)) }
        if showsTitle {
            blocks.append(Block(view: title, height: titleBlockHeight(column: column), gap: Dims.textGap))
        }
        if let message {
            blocks.append(Block(view: message, height: message.fittingHeight(width: column), gap: Dims.textGap))
        }
        if let detail {
            blocks.append(Block(view: detail, height: detail.fittingHeight(width: column), gap: Dims.detailGap))
        }
        return blocks
    }

    override package func layout() {
        super.layout()
        let width = columnWidth(in: bounds.width)
        let left = (bounds.width - width) / 2
        var y = ((bounds.height - fittingHeight(width: bounds.width)) / 2).rounded()
        for block in blocks(column: width) {
            let view = block.view
            let height = block.height
            if view === title {
                let titleWidth = titleWidth(column: width)
                // Wrapped at the width it needs on one line, the cell's own insets would break it.
                title.cell?.wraps = height > titleHeight
                let x = (bounds.width - titleWidth - dotWidth) / 2
                dot?.frame = NSRect(
                    x: x,
                    y: y + (titleHeight - Metrics.dotLarge) / 2,
                    width: Metrics.dotLarge,
                    height: Metrics.dotLarge
                )
                title.frame = NSRect(x: x + dotWidth, y: y, width: titleWidth, height: height)
            } else if view === glyph {
                view.frame = NSRect(x: left, y: y, width: width, height: height)
                glyph?.alignment = .center
            } else if view === icon {
                view.frame = NSRect(x: ((bounds.width - height) / 2).rounded(), y: y, width: height, height: height)
            } else {
                view.frame = NSRect(x: left, y: y, width: width, height: height)
            }
            y += height + block.gap
        }
        let widths = actions.map { ($0 as? ChromeButton)?.intrinsicContentSize.width ?? $0.fittingSize.width }
        let gap = EmptyStateMetrics.actionGap
        let rowWidth = widths.reduce(0, +) + gap * CGFloat(max(0, actions.count - 1))
        var x = ((bounds.width - rowWidth) / 2).rounded()
        for (action, actionWidth) in zip(actions, widths) {
            action.frame = NSRect(x: x, y: y, width: actionWidth, height: Metrics.dialogButtonHeight)
            x += actionWidth + gap
        }
    }
}

/// The place of an empty state that changes with what the area shows: holds one ``EmptyStateView`` over the whole
/// place, on the area's background, and swaps it for the next.
package final class EmptyStatePlace: FlippedView {
    private let background: RGBA?
    private(set) var shown: EmptyStateView?

    /// Creates the place; `background` fills it while a state shows, `nil` leaves the area's own.
    package init(background: RGBA? = nil) {
        self.background = background
        super.init(frame: .zero)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isOpaque: Bool { background != nil }

    /// Shows `state` in place of the one shown; `nil` hides the place.
    package func show(_ state: EmptyStateView?) {
        shown?.removeFromSuperview()
        shown = state
        isHidden = state == nil
        if let state {
            addSubview(state)
            state.frame = bounds
        }
    }

    override package func draw(_ dirtyRect: NSRect) {
        guard let background else { return }
        background.nsColor.setFill()
        bounds.fill()
    }

    override package func layout() {
        super.layout()
        shown?.frame = bounds
    }
}
