import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the list of background activities: `width: 400px; max-height: 360px; padding: 6px`, 4 over the status
/// bar; a machine's caps header `height: 28px`, 4 over the next machine's; a row `padding: 8px; gap: 4px` of 18-point
/// lines, the second and third 16 in; a 1-point line between a machine's rows, `margin: 0 8px`.
private enum ActivityPopoverMetrics {
    static let width = Metrics.noticeWidth
    static let maxHeight = Scale.length(360)
    static let padding = DesignTokens.Space.s6
    static let anchorGap = DesignTokens.Space.s4
    static let headerHeight: CGFloat = DesignTokens.Size.s28
    static let headerGap = DesignTokens.Space.s4
    static let rowPadding = DesignTokens.Space.s8
    static let lineGap = DesignTokens.Space.s4
    static let lineHeight: CGFloat = DesignTokens.Size.s18
    static let indent = DesignTokens.Space.s16
    static let dotGap = DesignTokens.Space.s8
    /// `.pct { min-width: 28px }`, 8 after the bar.
    static let shareWidth: CGFloat = DesignTokens.Size.s28
    static let shareGap = DesignTokens.Space.s8
    static let dividerInset = DesignTokens.Space.s8
}

/// The list of background activities over the corner of the status bar: a group per machine, This Mac first, a row
/// per activity with its bar, place and detail, and Cancel where it can stop.
///
/// It closes on a click outside it (the corner among the places), on Esc, and by itself once the last activity ends.
/// A click on a row opens the sheet that shows its activity, where it has one.
package final class ActivityPopover: Surface, OverlayMenu {
    private let center: ActivityCenter
    private let scrollView = ChromeScrollView()
    private let content = FlippedView()
    private var rows: [UUID: ActivityRow] = [:]
    private var headers: [ActivityMachine: MenuHeaderView] = [:]
    /// The lines between rows, by the row under them.
    private var lines: [UUID: Surface] = [:]
    private var order: [NSView] = []
    private var loop: ObservationLoop?
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?
    /// The popover's bottom edge in the host: it grows upward from there.
    private var bottom: CGFloat = 0

    /// The accessibility identifier the scenarios find the list by.
    package static let identifier = "backgroundTasksList"

    package init(center: ActivityCenter) {
        self.center = center
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.documentView = content
        let side = ActivityPopoverMetrics.padding - borderWidth
        scrollView.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        addSubview(scrollView)
        setAccessibilityElement(true)
        setAccessibilityRole(.popover)
        setAccessibilityLabel("Background tasks")
        setAccessibilityIdentifier(Self.identifier)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the list over `anchor`, its right edge on the anchor's.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - anchor: The corner, in window coordinates.
    ///   - onClose: Runs when the list closes for any reason.
    package func show(in window: NSWindow, anchor: NSRect, onClose: (() -> Void)? = nil) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        self.onClose = onClose
        let rect = host.convert(anchor, from: nil)
        let width = ActivityPopoverMetrics.width
        let margin = DesignTokens.Space.s8
        let x = max(margin, min(rect.maxX - width, host.bounds.width - width - margin))
        bottom = rect.minY - ActivityPopoverMetrics.anchorGap
        frame = NSRect(x: x, y: bottom, width: width, height: 0)
        loop = ObservationLoop { [weak self] in self?.render() }
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: self)
    }

    /// Closes the list.
    package func close() {
        guard let host else { return }
        self.host = nil
        loop?.cancel()
        loop = nil
        host.dismiss(self)
        onClose?()
        onClose = nil
    }

    // MARK: - Rows

    private func render() {
        let groups = center.byMachine
        guard !groups.isEmpty else {
            // The last activity ended: nothing is left to show.
            DispatchQueue.main.async { [weak self] in self?.close() }
            return
        }
        var order: [NSView] = []
        var keptRows: [UUID: ActivityRow] = [:]
        var keptHeaders: [ActivityMachine: MenuHeaderView] = [:]
        var keptDividers: [UUID: Surface] = [:]
        for group in groups {
            let header =
                headers[group.machine]
                ?? MenuHeaderView(
                    title: group.machine.name.uppercased(),
                    glyph: nil,
                    glyphColor: Theme.Color.textMuted,
                    icon: nil,
                    trailing: nil
                )
            keptHeaders[group.machine] = header
            order.append(header)
            for (index, activity) in group.activities.enumerated() {
                if index > 0 {
                    let divider = lines[activity.id] ?? Surface(background: Theme.Color.borderDivider)
                    keptDividers[activity.id] = divider
                    order.append(divider)
                }
                let row = rows[activity.id] ?? makeRow()
                row.show(activity)
                keptRows[activity.id] = row
                order.append(row)
            }
        }
        rows = keptRows
        headers = keptHeaders
        lines = keptDividers
        let kept = Set(order.map(ObjectIdentifier.init))
        for view in content.subviews where !kept.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        for view in order where view.superview !== content { content.addSubview(view) }
        self.order = order
        layoutContent()
    }

    private func makeRow() -> ActivityRow {
        let row = ActivityRow()
        row.onCancel = { [weak self] id in self?.cancel(id) }
        row.onOpen = { [weak self] reopen in
            self?.close()
            reopen()
        }
        return row
    }

    /// Cancel of a row: the activity stops, and the window says so for 3 seconds, as a reply to the user's action.
    private func cancel(_ id: UUID) {
        let place = center.activities.first { $0.id == id }?.place
        guard let reply = center.cancel(id), let window = host?.window else { return }
        NoticeStack.of(window)?.post(
            .message(NoticeMessage(.stopped, title: reply.title, detail: reply.detail)),
            category: nil,
            from: NoticeSource(projectName: place),
            lifetime: .reply
        )
    }

    /// Stacks the headers and rows and sizes the list to them.
    private func layoutContent() {
        typealias Dims = ActivityPopoverMetrics
        let width = Dims.width - Dims.padding * 2
        var y: CGFloat = 0
        for (index, view) in order.enumerated() {
            switch view {
            case let header as MenuHeaderView:
                if index > 0 { y += Dims.headerGap }
                header.frame = NSRect(x: 0, y: y, width: width, height: Dims.headerHeight)
                y += Dims.headerHeight
            case let row as ActivityRow:
                let height = row.fittingHeight
                row.frame = NSRect(x: 0, y: y, width: width, height: height)
                y += height
            default:
                view.frame = NSRect(x: Dims.dividerInset, y: y, width: width - Dims.dividerInset * 2, height: 1)
                y += 1
            }
        }
        let size = NSSize(width: width, height: y)
        if content.frame.size != size { content.setFrameSize(size) }
        var height = min(y + Dims.padding * 2, Dims.maxHeight)
        if host != nil { height = max(0, min(height, bottom - DesignTokens.Space.s8)) }
        let frame = NSRect(x: frame.minX, y: bottom - height, width: Dims.width, height: height)
        if self.frame != frame { self.frame = frame }
        scrollView.tile()
    }

    override package func layout() {
        super.layout()
        scrollView.frame = bounds.insetBy(dx: borderWidth, dy: ActivityPopoverMetrics.padding)
    }

    // MARK: - Keys

    override package var acceptsFirstResponder: Bool { true }

    override package func cancelOperation(_ sender: Any?) {
        close()
    }

    override package func keyDown(with event: NSEvent) {
        if event.keyCode == ActivityPopoverKey.escape {
            close()
        } else {
            super.keyDown(with: event)
        }
    }
}

private enum ActivityPopoverKey {
    static let escape: UInt16 = 53
}

/// One activity in the list: a pulsing dot, the title and Cancel; the bar with its share; the place and the detail.
private final class ActivityRow: FlippedView {
    private let dot = StatusDotView(.working, diameter: Metrics.dotLarge)
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let cancel = ChromeButton("Cancel", style: .link)
    private let bar = ActivityBar()
    private let share = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let line = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private var id: UUID?
    private var reopen: (() -> Void)?
    var onCancel: ((UUID) -> Void)?
    /// Opens the sheet of the row's activity; the list closes first.
    var onOpen: ((@escaping () -> Void) -> Void)?

    init() {
        super.init(frame: .zero)
        dot.pulses = true
        cancel.textFont = DesignTokens.Text.small.nsFont
        cancel.onPress = { [weak self] in
            guard let self, let id else { return }
            onCancel?(id)
        }
        share.alignment = .right
        [dot, title, cancel, bar, share, line].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ activity: Activity) {
        id = activity.id
        reopen = activity.reopen
        if title.stringValue != activity.title { title.stringValue = activity.title }
        cancel.isHidden = activity.cancel == nil
        bar.fraction = activity.progress?.fraction
        share.stringValue = activity.progress?.text ?? ""
        share.isHidden = activity.progress == nil
        let words = NSMutableAttributedString()
        let font = DesignTokens.Text.small.nsFont
        if let place = activity.place, !place.isEmpty {
            words.append(
                NSAttributedString(
                    string: place,
                    attributes: [.font: font, .foregroundColor: Theme.Color.textBody.nsColor]
                )
            )
            if !activity.detail.isEmpty { words.append(muted(" · ", font: font)) }
        }
        words.append(muted(activity.detail, font: font))
        if line.attributedStringValue != words { line.attributedStringValue = words }
        line.isHidden = words.length == 0
        setAccessibilityLabel(activity.summary)
        needsLayout = true
    }

    private func muted(_ text: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor])
    }

    /// The padding, the title line, the bar's line and the place's line when it says something.
    var fittingHeight: CGFloat {
        typealias Dims = ActivityPopoverMetrics
        let lines: CGFloat = line.isHidden ? 2 : 3
        return Dims.rowPadding * 2 + Dims.lineHeight * lines + Dims.lineGap * (lines - 1)
    }

    override func layout() {
        super.layout()
        typealias Dims = ActivityPopoverMetrics
        let inset = ActivityCornerMetrics.labelInset
        let left = Dims.rowPadding
        let right = bounds.width - Dims.rowPadding
        var y = Dims.rowPadding
        let side = Metrics.dotLarge
        dot.frame = NSRect(x: left, y: y + (Dims.lineHeight - side) / 2, width: side, height: side)
        var titleRight = right
        if !cancel.isHidden {
            let width = cancel.intrinsicContentSize.width
            cancel.frame = NSRect(x: right - width, y: y, width: width, height: Dims.lineHeight)
            titleRight -= width + Dims.dotGap
        }
        let titleX = left + side + Dims.dotGap - inset
        place(title, x: titleX, top: y, height: Dims.lineHeight, width: max(0, titleRight - titleX + inset))
        y += Dims.lineHeight + Dims.lineGap
        let indent = left + Dims.indent
        var barRight = right
        if !share.isHidden {
            let width = max(Dims.shareWidth, share.fittingWidth - inset * 2)
            place(share, x: right - width - inset, top: y, height: Dims.lineHeight, width: width + inset * 2)
            barRight -= width + Dims.shareGap
        }
        let barHeight = Metrics.activityBarHeight
        bar.frame = NSRect(
            x: indent,
            y: y + ((Dims.lineHeight - barHeight) / 2).rounded(),
            width: max(0, barRight - indent),
            height: barHeight
        )
        y += Dims.lineHeight + Dims.lineGap
        guard !line.isHidden else { return }
        place(line, x: indent - inset, top: y, height: Dims.lineHeight, width: max(0, right - indent + inset * 2))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let reopen else { return false }
        onOpen?(reopen)
        return true
    }

    // A click on the row, not on Cancel, opens the sheet of its activity.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let reopen else { return }
        onOpen?(reopen)
    }
}
