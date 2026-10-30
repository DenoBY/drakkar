import AppKit
import DrakkarCore
import DrakkarState

/// Sizes shared by the Git screens: the Commit window, the branch actions and the commit diff tab.
enum GitMetrics {
    /// The branch icon in titles: 13 points, 6 before the name.
    static let titleIcon: CGFloat = 13
    /// The `▾` of a branch that opens a menu, as on the Files copy chip.
    static let pickChevron: CGFloat = 10
    /// The copy menu of the Commit window, as wide as the Files one.
    static let copyMenuWidth = Scale.length(256)
    /// Rows of file lists: 28 points.
    static let fileRow = Scale.length(28)
    /// The tick box of file lists, drawn like the form checkbox.
    static let tickBox: CGFloat = 14
    /// Tick inside the box, as fractions of the box (the form checkbox's tick).
    static let tickStart = CGPoint(x: 0.25, y: 0.52)
    static let tickCorner = CGPoint(x: 0.43, y: 0.32)
    static let tickEnd = CGPoint(x: 0.76, y: 0.70)
    static let tickWidth: CGFloat = 1.8
    /// The dash of a partly checked group.
    static let dashInset: CGFloat = 0.27
    /// Small icons of chips and links.
    static let smallIcon: CGFloat = 12
    /// "Updated main · your changes stay in stash …" stays until it is closed; a day stands in for that.
    static let stashNoticeLifetime: Duration = .seconds(24 * 60 * 60)
    /// "Updating 5 projects…" stays until the update is done and closes it.
    static let progressNoticeLifetime: Duration = .seconds(60 * 60)
}

extension ProjectStore {
    /// The title of a git window of the project: `title` alone, with `in web` after it for one of the
    /// repositories of a folder of several.
    func gitTitle(_ title: String) -> String {
        repositoryName.map { "\(title) in \($0)" } ?? title
    }
}

/// Colours of file kinds and graph lanes.
enum GitColors {
    /// The colour a file name or kind letter takes: new green, changed blue, untracked red.
    static func kind(_ kind: FileChangeKind) -> RGBA {
        switch kind {
        case .added, .copied: Theme.Color.statusDone
        case .modified, .renamed: Theme.Color.statusWorking
        case .untracked, .conflicted: Theme.Color.statusError
        case .deleted: Theme.Color.textMuted
        }
    }

    /// A file name in a changed-files list: in the colour of its change; a deleted file's is muted and
    /// struck through, as IDEs show one, so it does not read as a problem.
    static func name(_ text: String, kind: FileChangeKind, font: NSFont) -> TextLabel {
        let label = TextLabel(text, font: font, color: Self.kind(kind))
        if let struck = struckName(text, kind: kind, font: font) { label.attributedStringValue = struck }
        return label
    }

    /// The struck-through name of a deleted file, as ``name(_:kind:font:)`` shows it; `nil` for any other change,
    /// whose name is plain text in the colour of its change.
    static func struckName(_ text: String, kind: FileChangeKind, font: NSFont) -> NSAttributedString? {
        guard kind == .deleted else { return nil }
        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: Self.kind(kind).nsColor,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            ]
        )
    }

    /// True when a file's type icon is dimmed like an ignored file's: the file is deleted.
    static func dimsIcon(_ kind: FileChangeKind) -> Bool {
        kind == .deleted
    }

    /// The icon of a changed file: by its type, but the plain grey outline for a deleted one, so every
    /// deleted file reads as grey as its struck-out name, a coloured type icon too.
    static func icon(_ name: String, kind: FileChangeKind) -> FileIconContent {
        kind == .deleted ? .outline(.file) : FileIconContent(fileName: name)
    }

    /// The kind letter of the Git log and the commit diff tab: `A`, `M`, `D`.
    static func letter(_ kind: FileChangeKind) -> String {
        switch kind {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .untracked: "U"
        case .conflicted: "!"
        }
    }

    /// The word for a file kind in diff headers: `new file`, `modified`.
    static func word(_ kind: FileChangeKind) -> String {
        switch kind {
        case .added: "new file"
        case .modified: "modified"
        case .deleted: "deleted"
        case .renamed: "renamed"
        case .copied: "copied"
        case .untracked: "not in git yet"
        case .conflicted: "conflicted"
        }
    }

    /// Colours of graph lanes: the trunk blue, the first branch purple, then the other status hues.
    static let lanes: [RGBA] = [
        Theme.Color.statusWorking, Theme.Color.statusRemote, Theme.Color.statusDone, Theme.Color.statusWaiting,
        Theme.Color.accentText, Theme.Color.ansi6, Theme.Color.statusError,
    ]

    static func lane(_ index: Int) -> RGBA {
        lanes[index % lanes.count]
    }
}

/// Dates and counts as the Git screens write them.
enum GitFormat {
    /// `Today 17:01`, `Yesterday 09:12`, `11.10.26, 20:53`.
    static func date(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday \(time)"
        }
        return "\(day(date, calendar: calendar)), \(time)"
    }

    /// `11.10.26 at 20:53`, whatever the locale.
    static func dayAndTime(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return "\(day(date, calendar: calendar)) at " + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `11.10.26`, or `11.10` without the year, whatever the locale.
    static func day(_ date: Date, withYear: Bool = true, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.day, .month, .year], from: date)
        let day = String(format: "%02d.%02d", parts.day ?? 0, parts.month ?? 0)
        return withYear ? day + String(format: ".%02d", (parts.year ?? 0) % 100) : day
    }

    /// The start of the day `11.10.26` (or `11.10.2026`) names; `nil` for text that is no such day, `31.02` too,
    /// which the calendar would read as early March.
    static func parseDay(_ text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3 else { return nil }
        let (day, month) = (numbers[0], numbers[1])
        let year = numbers[2] < 100 ? 2000 + numbers[2] : numbers[2]
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let read = calendar.dateComponents([.day, .month, .year], from: date)
        return read.day == day && read.month == month && read.year == year ? date : nil
    }

    /// `+12 −4` in green and red; `muted` uses body text, as on a selected row.
    static func counts(additions: Int?, deletions: Int?, muted: Bool = false, font: NSFont) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let add = muted ? Theme.Color.textBody : Theme.Color.statusDone
        let del = muted ? Theme.Color.textBody : Theme.Color.statusError
        if let additions, additions > 0 || (deletions ?? 0) == 0 {
            text.append(
                NSAttributedString(string: "+\(additions)", attributes: [.font: font, .foregroundColor: add.nsColor])
            )
        }
        if let deletions, deletions > 0 {
            let prefix = text.length > 0 ? " " : ""
            text.append(
                NSAttributedString(
                    string: "\(prefix)−\(deletions)",
                    attributes: [.font: font, .foregroundColor: del.nsColor]
                )
            )
        }
        if additions == nil && deletions == nil {
            text.append(
                NSAttributedString(
                    string: "binary",
                    attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
                )
            )
        }
        return text
    }

    /// An uppercase panel label with the caps letter spacing.
    static func caps(_ text: String, color: RGBA = Theme.Color.textMuted) -> NSAttributedString {
        let style = DesignTokens.Text.labelCaps
        return NSAttributedString(
            string: text,
            attributes: [
                .font: style.nsFont, .foregroundColor: color.nsColor, .kern: style.kern,
            ]
        )
    }

    /// Text in one font and colour.
    static func text(_ string: String, _ font: NSFont, _ color: RGBA) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color.nsColor])
    }
}

/// `⎇ main → origin/main  4 files · +128 −34` after a dialog title.
///
/// Branch names too long for the row are cut in the middle, before the summary is, and shown whole in the
/// tooltip.
package final class BranchTitle: FlippedView {
    /// Opens a menu from the branch, which then shows `▾` like the Files copy chip; `nil` keeps it plain text.
    package var onPick: (() -> Void)? {
        didSet {
            chevron.isHidden = onPick == nil
            pickArea.showsPointingHand = onPick != nil
            needsLayout = true
        }
    }
    /// Highlights the branch while its menu is open.
    package var isPickOn = false {
        didSet { pickArea.background = isPickOn ? Theme.Color.surfaceSelected : nil }
    }
    private let pickArea = Surface(cornerRadius: DesignTokens.Radius.sm)
    private let icon = IconView(.branch, size: GitMetrics.titleIcon, color: Theme.Color.statusRemote)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let arrow = TextLabel("", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let target = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let chevron = IconView(.chevronDown, size: GitMetrics.pickChevron, color: Theme.Color.textMuted)
    private let summary = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let trailing = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)

    /// Creates the accessory; set its text with ``show(branch:arrow:target:summary:trailing:)``.
    package init() {
        super.init(frame: .zero)
        chevron.isHidden = true
        name.lineBreakMode = .byTruncatingMiddle
        target.lineBreakMode = .byTruncatingMiddle
        [pickArea, icon, name, arrow, target, chevron, summary, trailing].forEach(addSubview)
    }

    /// The branch, as a menu anchor.
    package var pickFrame: NSRect { pickArea.frame }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard onPick != nil, let local = superview.map({ convert(point, from: $0) }) else {
            return super.hitTest(point)
        }
        return pickArea.frame.contains(local) ? self : super.hitTest(point)
    }

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let onPick, pickArea.frame.contains(point) {
            onPick()
        } else {
            super.mouseDown(with: event)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the branch, an optional arrow and target, a summary and a note at the right edge.
    func show(
        branch: String,
        arrow: String? = nil,
        target: String? = nil,
        summary: NSAttributedString? = nil,
        trailing: String? = nil
    ) {
        name.stringValue = branch
        if let arrow, let target {
            self.arrow.stringValue = arrow
            self.target.stringValue = target
        } else {
            self.arrow.stringValue = ""
            self.target.stringValue = ""
        }
        self.summary.attributedStringValue = summary ?? NSAttributedString()
        self.trailing.stringValue = trailing ?? ""
        needsLayout = true
    }

    /// As wide as the dialog lets it be, so the trailing note reaches the right edge.
    override package var fittingSize: NSSize {
        NSSize(width: .greatestFiniteMagnitude, height: DesignTokens.Size.control)
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        icon.frame = NSRect(
            x: 0,
            y: (height - GitMetrics.titleIcon) / 2,
            width: GitMetrics.titleIcon,
            height: GitMetrics.titleIcon
        )
        var x = GitMetrics.titleIcon + DesignTokens.Space.s6
        // The dialog lets the accessory run 6 points past its right inset.
        let right = bounds.width - DesignTokens.Space.s6
        let trailingWidth = trailing.stringValue.isEmpty ? 0 : trailing.fittingWidth
        let summaryGap = DesignTokens.Space.s10 - DesignTokens.Space.s4
        let chip = onPick == nil ? 0 : DesignTokens.Space.s2 + GitMetrics.pickChevron + DesignTokens.Space.s6
        let room = right - trailingWidth - summary.fittingWidth - summaryGap - chip - x
        let widths = namesWidths(room: room)
        place(name, x: x, height: height, width: widths.branch)
        x += widths.branch
        if !arrow.stringValue.isEmpty {
            place(arrow, x: x, height: height, width: arrow.fittingWidth)
            x += arrow.fittingWidth
            place(target, x: x, height: height, width: widths.target)
            x += widths.target
        }
        arrow.isHidden = arrow.stringValue.isEmpty
        target.isHidden = arrow.isHidden
        let isCut = widths.branch < name.fittingWidth || (!target.isHidden && widths.target < target.fittingWidth)
        toolTip = isCut ? name.stringValue + arrow.stringValue + target.stringValue : nil
        if onPick != nil {
            x += DesignTokens.Space.s2
            chevron.frame = NSRect(
                x: x,
                y: (height - GitMetrics.pickChevron) / 2,
                width: GitMetrics.pickChevron,
                height: GitMetrics.pickChevron
            )
            x += GitMetrics.pickChevron
            // The chip's padding reaches past the icon, so the branch stays where plain text has it.
            let padding = DesignTokens.Space.s6
            pickArea.frame = NSRect(x: -padding, y: 0, width: x + padding * 2, height: height)
            x += padding
        }
        pickArea.isHidden = onPick == nil
        x += summaryGap
        if trailingWidth > 0 { place(trailing, x: right - trailingWidth, height: height, width: trailingWidth) }
        place(summary, x: x, height: height, width: max(0, min(summary.fittingWidth, right - trailingWidth - x)))
    }

    /// Widths of the branch and the target in `room`: whole when they fit, else the longer one is cut
    /// first, and both to half of what the arrow leaves when both are long.
    private func namesWidths(room: CGFloat) -> (branch: CGFloat, target: CGFloat) {
        let branch = name.fittingWidth
        guard !arrow.stringValue.isEmpty else { return (min(branch, max(0, room)), 0) }
        let target = target.fittingWidth
        let names = max(0, room - arrow.fittingWidth)
        guard branch + target > names else { return (branch, target) }
        let half = names / 2
        if branch <= half { return (branch, names - branch) }
        if target <= half { return (names - target, target) }
        return (half, half)
    }
}

/// A checkbox square: accent with a tick when checked, a dash when partly checked.
final class GitTickBox: NSView {
    var state: GroupCheck = .none {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        Self.draw(state, in: bounds)
    }

    /// Draws the square in `state` filling `rect` of the current flipped context, as the view shows it.
    static func draw(_ state: GroupCheck, in rect: NSRect) {
        let radius = DesignTokens.Radius.xs
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        guard state != .none else {
            Theme.Color.borderControl.nsColor.setStroke()
            path.lineWidth = 1
            path.stroke()
            return
        }
        Theme.Color.accent.nsColor.setFill()
        path.fill()
        let mark = NSBezierPath()
        // Flipped context: the tick's fractions are measured from the top here.
        func point(_ fraction: CGPoint) -> NSPoint {
            NSPoint(x: rect.minX + rect.width * fraction.x, y: rect.minY + rect.height * (1 - fraction.y))
        }
        if state == .all {
            mark.move(to: point(GitMetrics.tickStart))
            mark.line(to: point(GitMetrics.tickCorner))
            mark.line(to: point(GitMetrics.tickEnd))
        } else {
            mark.move(to: NSPoint(x: rect.minX + rect.width * GitMetrics.dashInset, y: rect.midY))
            mark.line(to: NSPoint(x: rect.minX + rect.width * (1 - GitMetrics.dashInset), y: rect.midY))
        }
        mark.lineWidth = GitMetrics.tickWidth
        mark.lineCapStyle = .round
        mark.lineJoinStyle = .round
        Theme.Color.backdrop.nsColor.setStroke()
        mark.stroke()
    }
}

/// A clickable row or panel; the base of the Git screens' list rows.
package class ClickableSurface: Surface {
    /// Runs on a click that ends inside.
    var onClick: (() -> Void)? {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    override package func resetCursorRects() {
        if onClick != nil { addPointingHand() }
    }

    override package func mouseDown(with event: NSEvent) {}

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override package func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

/// Text with an icon before or after it, as `‹ Prev file` and `Next file ›`; text-disabled when off.
package final class TextIconButton: ClickableSurface {
    private let label: TextLabel
    private let icon: GitIconView
    private let iconFirst: Bool
    var isEnabled = true {
        didSet {
            label.color = isEnabled ? Theme.Color.textPrimary : Theme.Color.textDisabled
            icon.color = label.color
            window?.invalidateCursorRects(for: self)
        }
    }

    init(_ title: String, icon: GitIcon, iconFirst: Bool) {
        label = TextLabel(title, style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
        self.icon = GitIconView(icon, color: Theme.Color.textPrimary)
        self.iconFirst = iconFirst
        super.init(cornerRadius: DesignTokens.Radius.sm)
        addSubview(label)
        addSubview(self.icon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        DesignTokens.Space.s8 * 2 + label.fittingWidth + DesignTokens.Space.s4 + GitMetrics.smallIcon
    }

    override package func layout() {
        super.layout()
        let size = GitMetrics.smallIcon
        let iconY = (bounds.height - size) / 2
        if iconFirst {
            icon.frame = NSRect(x: DesignTokens.Space.s8, y: iconY, width: size, height: size)
            place(
                label,
                x: DesignTokens.Space.s8 + size + DesignTokens.Space.s4,
                height: bounds.height,
                width: label.fittingWidth
            )
        } else {
            place(label, x: DesignTokens.Space.s8, height: bounds.height, width: label.fittingWidth)
            icon.frame = NSRect(
                x: DesignTokens.Space.s8 + label.fittingWidth + DesignTokens.Space.s4,
                y: iconY,
                width: size,
                height: size
            )
        }
    }

    override package func resetCursorRects() {
        if isEnabled { super.resetCursorRects() }
    }

    override package func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        super.mouseUp(with: event)
    }

    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        return super.accessibilityPerformPress()
    }

    override package func isAccessibilityEnabled() -> Bool { isEnabled }
}
