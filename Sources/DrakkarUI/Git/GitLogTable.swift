import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the log rows: the graph, the subject, project 64 in a folder of several repositories, author 84 and
/// date 108 on the right, 10 between columns, `padding: 0 12px 0 4px`, rows 26.
enum LogTableMetrics {
    static let row: CGFloat = DesignTokens.Size.s26
    static let leftPadding: CGFloat = DesignTokens.Space.s4
    static let rightPadding: CGFloat = DesignTokens.Space.s12
    static let columnGap: CGFloat = DesignTokens.Space.s10
    static let projectWidth = Scale.length(64)
    static let authorWidth = Scale.length(84)
    static let dateWidth = Scale.length(108)
    /// The table scrolls sideways below this width.
    static let minimumWidth = Scale.length(620)
    /// The graph: lane 0 at x 8, lanes 14 apart, nodes of radius 4, 2-point lines.
    static let laneStart: CGFloat = DesignTokens.Space.s8
    static let laneGap: CGFloat = DesignTokens.Space.s14
    static let nodeRadius: CGFloat = DesignTokens.Space.s4
    static let lineWidth: CGFloat = 2
    /// The widest graph before lanes are clipped.
    static let graphMaximum = Scale.length(160)
    /// Ref chips: a 12-point tag icon, 4 before the name, chips 8 apart; a remote twin's icon 6 to the right.
    static let chipIcon: CGFloat = 12
    static let chipIconGap: CGFloat = DesignTokens.Space.s4
    static let chipTwinOffset: CGFloat = 6
    static let chipGap: CGFloat = DesignTokens.Space.s8
    /// The tag icon on its 24-point grid: the outline that parts a twin's icons and the hole.
    static let tagGrid: CGFloat = 24
    static let tagOutline: CGFloat = 2
    static let tagHole = CGRect(x: 5.9, y: 5.9, width: 3.2, height: 3.2)
    /// Least name width a chip shortens to; shorter forms say nothing.
    static let chipMinimumText: CGFloat = DesignTokens.Size.s30
    /// Least subject width kept while chips can still shorten.
    static let subjectMinimum = Scale.length(80)

    /// The left edge of a row's subject: right after the rightmost lane the row draws, nodes and passing
    /// lines alike, within the clipped graph.
    static func subjectX(for row: GraphRow?) -> CGFloat {
        let lane = CGFloat(max(0, (row?.width ?? 1) - 1))
        let graph = min(graphMaximum, laneStart + lane * laneGap + nodeRadius)
        return leftPadding + graph + columnGap
    }
}

/// A ref shown as a chip next to the author: tag icons in the colour of its kind and the name.
struct RefChip: Hashable {
    enum Kind: Hashable {
        case local, remote, tag
        /// A local branch and its remote twin on one commit: both icons, one name.
        case twin
    }

    var name: String
    var kind: Kind

    /// Colours of the tag icons, back to front.
    var iconColors: [RGBA] {
        switch kind {
        case .local: [Theme.Color.accentText]
        case .remote: [Theme.Color.statusRemote]
        case .tag: [Theme.Color.statusWaiting]
        case .twin: [Theme.Color.statusRemote, Theme.Color.accentText]
        }
    }

    /// Width of the icons and the gap before the name.
    var chrome: CGFloat {
        let icons = LogTableMetrics.chipIcon + (kind == .twin ? LogTableMetrics.chipTwinOffset : 0)
        return icons + LogTableMetrics.chipIconGap
    }

    /// Chips for the refs of a commit; a local branch and its remote twin share one chip.
    ///
    /// - Parameters:
    ///   - refs: The commit's refs in git's order.
    ///   - remotes: Names of the remotes, to split remote branch names.
    /// - Returns: The chips in git's order.
    static func chips(for refs: [Ref], remotes: [String]) -> [RefChip] {
        let remoteRefs = refs.filter { $0.kind == .remote }.map { GitText.remoteBranch($0.name, remotes: remotes) }
        let branches = refs.filter { $0.kind == .local || ($0.kind == .head && $0.name != "HEAD") }
        let localNames = Set(branches.map(\.name))
        // A remote branch whose local twin is on the same commit is told by the shared chip.
        let twins = remoteRefs.filter { !$0.remote.isEmpty && localNames.contains($0.branch) }
        let used = Set(twins.map { "\($0.remote)/\($0.branch)" })
        var result: [RefChip] = []
        for ref in refs {
            switch ref.kind {
            case .head where ref.name == "HEAD":
                result.append(RefChip(name: "HEAD", kind: .local))
            case .head, .local:
                let hasTwin = twins.contains { $0.branch == ref.name }
                result.append(RefChip(name: ref.name, kind: hasTwin ? .twin : .local))
            case .remote where !used.contains(ref.name):
                result.append(RefChip(name: ref.name, kind: .remote))
            case .remote:
                continue
            case .tag:
                result.append(RefChip(name: ref.name, kind: .tag))
            }
        }
        return result
    }

    /// Names the chip can show, from the whole one to the shortest: path segments dropped from the left
    /// (`../PP-113-new`), then the end cut with an ellipsis down to `chipMinimumText`.
    ///
    /// - Parameter measure: Width of a name as drawn.
    /// - Returns: The forms with their chip widths, widest first.
    func forms(measure: (String) -> CGFloat) -> ChipForms {
        let segments = name.split(separator: "/", omittingEmptySubsequences: false)
        var texts = [name]
        for start in segments.indices.dropFirst() {
            texts.append("../" + segments[start...].joined(separator: "/"))
        }
        let last = Array(texts[texts.count - 1])
        for count in stride(from: last.count - 1, to: 0, by: -1) {
            let cut = String(last[..<count]) + "…"
            texts.append(cut)
            if measure(cut) < LogTableMetrics.chipMinimumText { break }
        }
        var kept: [String] = []
        var widths: [CGFloat] = []
        for (index, text) in texts.enumerated() {
            let width = measure(text)
            guard index == 0 || width >= LogTableMetrics.chipMinimumText else { continue }
            kept.append(text)
            widths.append(chrome + width)
        }
        return ChipForms(chip: self, texts: kept, widths: widths)
    }
}

/// A chip with the names it can shrink to and the chip width of each, measured once.
struct ChipForms: Hashable {
    var chip: RefChip
    var texts: [String]
    var widths: [CGFloat]
}

/// Where the subject and the ref chips of one log row go.
struct LogRowLayout: Equatable {
    struct PlacedChip: Equatable {
        var chip: RefChip
        var text: String
        var x: CGFloat
        var width: CGFloat
    }

    /// The span the subject is drawn in, cut with an ellipsis.
    var subject: Range<CGFloat>
    var chips: [PlacedChip]

    /// Lays out a row: chips flush right against `right`, the subject from `left` up to them.
    ///
    /// While the room is short, the widest chip takes its next shorter form, one step at a time, until the
    /// subject keeps `subjectMinimum` (or its whole width, when shorter); chips at their shortest stay and
    /// the subject is cut further. Chips that do not fit even then are left out from the last.
    ///
    /// - Parameters:
    ///   - subjectWidth: Width of the whole subject.
    ///   - chips: The row's chips in git's order.
    ///   - left: Where the subject starts.
    ///   - right: Where the chips end, a column gap before the author.
    /// - Returns: The spans of the subject and the chips.
    static func fit(subjectWidth: CGFloat, chips: [ChipForms], from left: CGFloat, to right: CGFloat) -> LogRowLayout {
        typealias Dims = LogTableMetrics
        let room = right - left
        var shown = chips.count
        while true {
            let candidates = Array(chips.prefix(shown))
            let budget = room - (shown > 0 ? Dims.chipGap : 0) - min(subjectWidth, Dims.subjectMinimum)
            let steps = shorten(candidates, within: budget)
            let total = width(of: candidates, at: steps)
            if shown == 0 || total <= room {
                var x = right - total
                var placed: [PlacedChip] = []
                for (forms, step) in zip(candidates, steps) {
                    let width = forms.widths[step]
                    placed.append(PlacedChip(chip: forms.chip, text: forms.texts[step], x: x, width: width))
                    x += width + Dims.chipGap
                }
                let subjectRight = shown > 0 ? right - total - Dims.chipGap : right
                let end = max(left, min(left + subjectWidth, subjectRight))
                return LogRowLayout(subject: left..<end, chips: placed)
            }
            shown -= 1
        }
    }

    /// Steps of each chip down its forms until the chips fit in `budget` or none can shorten.
    private static func shorten(_ chips: [ChipForms], within budget: CGFloat) -> [Int] {
        var steps = Array(repeating: 0, count: chips.count)
        while width(of: chips, at: steps) > budget {
            let widest = chips.indices
                .filter { steps[$0] < chips[$0].widths.count - 1 }
                .max { chips[$0].widths[steps[$0]] < chips[$1].widths[steps[$1]] }
            guard let widest else { break }
            steps[widest] += 1
        }
        return steps
    }

    private static func width(of chips: [ChipForms], at steps: [Int]) -> CGFloat {
        guard !chips.isEmpty else { return 0 }
        let widths = zip(chips, steps).map { $0.widths[$1] }
        return widths.reduce(0, +) + CGFloat(chips.count - 1) * LogTableMetrics.chipGap
    }
}

/// The commits of the log with their graph, drawn row by row for the visible part only.
final class GitLogTable: NSView {
    var onSelect: ((Commit) -> Void)?
    /// Open in Review: a double-click on a row, or ↵ on the selected one.
    var onOpen: ((Commit) -> Void)?
    /// The right click on a row, after it is selected, at its point in the window.
    var onMenu: ((Commit, NSPoint) -> Void)?
    private var commits: [Commit] = []
    private var graph: [GraphRow] = []
    private var chips: [[ChipForms]] = []
    private var remotes: [String] = []
    private var selected: Commit?
    /// True in a folder of several repositories: each row names its project before the author.
    private var showsProject = false
    /// The rows as VoiceOver gets them, `nil` until it asks for the commits shown.
    private var rowElements: [DrawnRowElement]?

    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { true }

    /// Shows commits; `graph` is empty when the filters cut the history, or the commits come from several
    /// repositories, and only dots are drawn.
    func show(
        commits: [Commit],
        graph: [GraphRow],
        remotes: [String],
        selected: Commit?,
        showsProject: Bool = false
    ) {
        let changed = commits != self.commits || graph != self.graph || remotes != self.remotes
        if commits != self.commits || selected != self.selected || showsProject != self.showsProject {
            rowElements = nil
        }
        self.commits = commits
        self.graph = graph
        self.remotes = remotes
        self.selected = selected
        self.showsProject = showsProject
        if changed {
            let font = DesignTokens.Text.caption.nsFont
            let measure = { (text: String) in ceil((text as NSString).size(withAttributes: [.font: font]).width) }
            chips = commits.map { commit in
                RefChip.chips(for: commit.refs, remotes: remotes).map { $0.forms(measure: measure) }
            }
        }
        resize()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// Fits the table to the scroll view's width and the number of rows.
    func resize() {
        let width = max(LogTableMetrics.minimumWidth, enclosingScrollView?.contentSize.width ?? 0)
        let height = max(CGFloat(commits.count) * LogTableMetrics.row, enclosingScrollView?.contentSize.height ?? 0)
        if frame.size != NSSize(width: width, height: height) {
            setFrameSize(NSSize(width: width, height: height))
        }
    }

    /// Scrolls the selected commit into view.
    func revealSelection() {
        guard let index = commits.firstIndex(where: isSelected) else { return }
        scrollToVisible(rowRect(index))
    }

    private func isSelected(_ commit: Commit) -> Bool {
        commit.hash == selected?.hash && commit.project == selected?.project
    }

    /// Where the author's column starts in a row; the project's column comes before it.
    private func authorX(in row: NSRect) -> CGFloat {
        row.maxX - LogTableMetrics.rightPadding - LogTableMetrics.dateWidth - LogTableMetrics.columnGap
            - LogTableMetrics.authorWidth
    }

    /// Where the columns before the chips start: the project's, else the author's.
    private func metaX(in row: NSRect) -> CGFloat {
        let author = authorX(in: row)
        return showsProject ? author - LogTableMetrics.columnGap - LogTableMetrics.projectWidth : author
    }

    private func rowRect(_ index: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(index) * LogTableMetrics.row, width: bounds.width, height: LogTableMetrics.row)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard !commits.isEmpty else { return }
        let first = max(0, Int(dirtyRect.minY / LogTableMetrics.row))
        let last = min(commits.count - 1, Int(dirtyRect.maxY / LogTableMetrics.row))
        guard first <= last else { return }
        for index in first...last { drawRow(index) }
    }

    private func drawRow(_ index: Int) {
        let commit = commits[index]
        let rect = rowRect(index)
        let isSelected = isSelected(commit)
        if isSelected {
            Theme.Color.surfaceSelected.nsColor.setFill()
            rect.fill()
        }
        drawGraph(index: index, in: rect)
        typealias Dims = LogTableMetrics
        let dateX = rect.maxX - Dims.rightPadding - Dims.dateWidth
        let authorX = authorX(in: rect)
        let meta = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        let messageColor =
            isSelected
            ? Theme.Color.textPrimary : (commit.parents.count > 1 ? Theme.Color.textMuted : Theme.Color.textBody)
        let subject = GitFormat.text(commit.subject, Typography.row, messageColor)
        let layout = rowLayout(index, subject: subject)
        _ = drawText(subject, in: layout.subject, row: rect)
        let background = isSelected ? Theme.Color.surfaceSelected : Theme.Color.surfaceChrome
        let chipText = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        for chip in layout.chips {
            drawChip(chip, row: rect, background: background, text: chipText)
        }
        if showsProject, let project = commit.project {
            let name = GitFormat.text(project, DesignTokens.Text.monoSmall.nsFont, meta)
            let projectX = metaX(in: rect)
            _ = drawText(name, in: projectX..<projectX + Dims.projectWidth, row: rect)
        }
        let author = GitFormat.text(commit.author, Typography.row, meta)
        _ = drawText(author, in: authorX..<authorX + Dims.authorWidth, row: rect)
        let date = GitFormat.text(GitFormat.date(commit.date), Typography.rowDigits, meta)
        _ = drawText(date, in: dateX..<dateX + Dims.dateWidth, row: rect)
    }

    /// Draws one line of text within `span`, cut with an ellipsis; returns the width it took.
    private func drawText(_ text: NSAttributedString, in span: Range<CGFloat>, row: NSRect) -> CGFloat {
        guard !span.isEmpty else { return 0 }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let styled = NSMutableAttributedString(attributedString: text)
        styled.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: styled.length))
        let size = styled.size()
        let width = min(ceil(size.width), span.upperBound - span.lowerBound)
        styled.draw(
            with: NSRect(
                x: span.lowerBound,
                y: row.minY + (row.height - size.height) / 2,
                width: width,
                height: size.height
            ),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
        return width
    }

    /// Where the subject and the chips of a row go at the table's current width.
    func rowLayout(_ index: Int) -> LogRowLayout {
        rowLayout(index, subject: GitFormat.text(commits[index].subject, Typography.row, Theme.Color.textBody))
    }

    private func rowLayout(_ index: Int, subject: NSAttributedString) -> LogRowLayout {
        typealias Dims = LogTableMetrics
        let rect = rowRect(index)
        return LogRowLayout.fit(
            subjectWidth: ceil(subject.size().width),
            chips: chips[index],
            from: rect.minX + Dims.subjectX(for: index < graph.count ? graph[index] : nil),
            to: metaX(in: rect) - Dims.columnGap
        )
    }

    private func drawChip(_ placed: LogRowLayout.PlacedChip, row: NSRect, background: RGBA, text color: RGBA) {
        typealias Dims = LogTableMetrics
        let colors = placed.chip.iconColors
        for (order, color) in colors.enumerated() {
            let x = placed.x + CGFloat(colors.count - 1 - order) * Dims.chipTwinOffset
            drawTag(at: NSPoint(x: x, y: row.midY - Dims.chipIcon / 2), color: color, background: background)
        }
        let text = GitFormat.text(placed.text, DesignTokens.Text.caption.nsFont, color)
        _ = drawText(text, in: placed.x + placed.chip.chrome..<placed.x + placed.width, row: row)
    }

    /// Draws a filled `Icon.tag` with its hole, outlined in the row's background so a twin's icons part.
    private func drawTag(at origin: NSPoint, color: RGBA, background: RGBA) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        typealias Dims = LogTableMetrics
        let grid = Dims.tagGrid
        let hole = Dims.tagHole
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: Dims.chipIcon / grid, y: Dims.chipIcon / grid)
        context.addPath(Icon.tag.path)
        context.setFillColor(color.nsColor.cgColor)
        context.fillPath()
        context.addPath(Icon.tag.path)
        context.setStrokeColor(background.nsColor.cgColor)
        context.setLineWidth(Dims.tagOutline)
        context.setLineJoin(.round)
        context.strokePath()
        context.setFillColor(background.nsColor.cgColor)
        context.fillEllipse(in: hole)
        context.restoreGState()
    }

    private func laneX(_ lane: Int, in row: NSRect) -> CGFloat {
        row.minX + LogTableMetrics.leftPadding + LogTableMetrics.laneStart + CGFloat(lane) * LogTableMetrics.laneGap
    }

    /// A merge's parent can join a lane that passes the merge by, and then the lane goes on beside the turn.
    static func origins(of lane: Int, under above: GraphRow?) -> [Int] {
        guard let above, above.lane != lane,
            above.lines.contains(where: { $0.kind == .outOfNode && $0.lane == lane })
        else { return [lane] }
        let straight = above.lines.contains { $0.kind == .through && $0.lane == lane }
        return straight ? [lane, above.lane] : [above.lane]
    }

    private func drawGraph(index: Int, in row: NSRect) {
        typealias Dims = LogTableMetrics
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let clip = NSRect(x: row.minX, y: row.minY, width: Dims.leftPadding + Dims.graphMaximum, height: row.height)
        context.clip(to: clip)
        let centerY = row.midY
        guard index < graph.count else {
            fillNode(at: NSPoint(x: laneX(0, in: row), y: centerY), color: GitColors.lane(0), context: context)
            context.restoreGState()
            return
        }
        let cell = graph[index]
        let nodeX = laneX(cell.lane, in: row)
        context.setLineWidth(Dims.lineWidth)
        context.setLineCap(.butt)
        // A line that changes lanes runs straight from one row's dot level to the
        // next one's; each row draws its half, the clip cutting it at the row's edge.
        let step = row.height
        let previous = index > 0 ? graph[index - 1] : nil
        let next = index + 1 < graph.count ? graph[index + 1] : nil
        func fromAbove(_ lane: Int) -> [CGPoint] {
            Self.origins(of: lane, under: previous).map { CGPoint(x: laneX($0, in: row), y: centerY - step) }
        }
        // Where the line on `lane` goes: the dot below when it turns off the lane into it.
        func toBelow(_ lane: Int) -> CGPoint {
            let turns = next.map { below in
                below.lane != lane && below.lines.contains { $0.kind == .intoNode && $0.lane == lane }
            }
            let to = turns == true ? next?.lane ?? lane : lane
            return CGPoint(x: laneX(to, in: row), y: centerY + step)
        }
        let node = CGPoint(x: nodeX, y: centerY)
        for line in cell.lines {
            let x = laneX(line.lane, in: row)
            let path = CGMutablePath()
            switch line.kind {
            case .through:
                for origin in fromAbove(line.lane) {
                    path.move(to: origin)
                    path.addLine(to: CGPoint(x: x, y: centerY))
                }
                path.addLine(to: toBelow(line.lane))
            case .intoNode:
                for origin in x == nodeX ? fromAbove(line.lane) : [CGPoint(x: x, y: centerY - step)] {
                    path.move(to: origin)
                    path.addLine(to: node)
                }
            case .outOfNode:
                path.move(to: node)
                path.addLine(to: x == nodeX ? toBelow(line.lane) : CGPoint(x: x, y: centerY + step))
            }
            context.addPath(path)
            context.setStrokeColor(GitColors.lane(line.color).nsColor.cgColor)
            context.strokePath()
        }
        fillNode(at: NSPoint(x: nodeX, y: centerY), color: GitColors.lane(cell.color), context: context)
        context.restoreGState()
    }

    private func fillNode(at center: NSPoint, color: RGBA, context: CGContext) {
        let radius = LogTableMetrics.nodeRadius
        context.setFillColor(color.nsColor.cgColor)
        context.fillEllipse(
            in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        )
    }

    // MARK: - Mouse and keys

    override func resetCursorRects() {
        addPointingHand(
            over: NSRect(x: 0, y: 0, width: bounds.width, height: CGFloat(commits.count) * LogTableMetrics.row)
        )
    }

    /// A click selects the row; a double-click opens it in Review, a ⌃-click, the Mac's right click, opens its menu.
    override func mouseDown(with event: NSEvent) {
        guard let commit = select(at: event) else { return }
        if event.modifierFlags.contains(.control) {
            onMenu?(commit, event.locationInWindow)
        } else if event.clickCount == 2 {
            onOpen?(commit)
        }
    }

    /// Selects the row, as a click does, and opens its menu.
    override func rightMouseDown(with event: NSEvent) {
        guard let commit = select(at: event) else { return }
        onMenu?(commit, event.locationInWindow)
    }

    /// Takes the keyboard and selects the commit of the row under `event`, `nil` below the last row.
    private func select(at event: NSEvent) -> Commit? {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let index = Int(point.y / LogTableMetrics.row)
        guard point.y >= 0, commits.indices.contains(index) else { return nil }
        onSelect?(commits[index])
        return commits[index]
    }

    override func keyDown(with event: NSEvent) {
        let down: UInt16 = 125
        let up: UInt16 = 126
        let isReturn = event.specialKey == .carriageReturn || event.specialKey == .enter
        if isReturn, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
            let commit = commits.first(where: isSelected)
        {
            onOpen?(commit)
            return
        }
        guard event.keyCode == down || event.keyCode == up, !commits.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let current = commits.firstIndex(where: isSelected) ?? -1
        let next = max(0, min(commits.count - 1, current + (event.keyCode == down ? 1 : -1)))
        onSelect?(commits[next])
        scrollToVisible(rowRect(next))
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .list }

    override func accessibilityLabel() -> String? { "Commits" }

    override func accessibilityChildren() -> [Any]? {
        if let rowElements { return rowElements }
        // Made once per list of commits and selection, when VoiceOver first asks: the log reads up to a thousand.
        let made = commits.indices.map { index in
            let commit = commits[index]
            let project = showsProject ? commit.project.map { "\($0), " } ?? "" : ""
            return DrawnRowElement(
                label: commit.subject,
                frame: rowRect(index),
                parent: self,
                isSelected: isSelected(commit),
                value: "\(project)\(commit.author), \(GitFormat.date(commit.date))"
            ) { [weak self] in self?.pick(commit) ?? false }
        }
        rowElements = made
        return made
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let rowElements else { return }
        for (index, element) in rowElements.enumerated() { element.setAccessibilityFrameInParentSpace(rowRect(index)) }
    }

    /// Selects `commit` as a click does; false when the log no longer shows it.
    private func pick(_ commit: Commit) -> Bool {
        guard commits.contains(where: { $0.hash == commit.hash && $0.project == commit.project }) else { return false }
        onSelect?(commit)
        return true
    }
}
