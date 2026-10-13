import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the log rows, from the Git panel of `Main.dc.html` and `CommitDiff.dc.html`:
/// `grid-template-columns: 36px 1fr 84px 108px`, `column-gap: 10px`, `padding: 0 12px 0 4px`, rows 26.
enum LogTableMetrics {
    static let row: CGFloat = 26
    static let leftPadding: CGFloat = 4
    static let rightPadding: CGFloat = 12
    static let columnGap: CGFloat = 10
    static let authorWidth: CGFloat = 84
    static let dateWidth: CGFloat = 108
    /// The table scrolls sideways below this width.
    static let minimumWidth: CGFloat = 620
    /// The graph: lane 0 at x 8, lanes 14 apart, nodes of radius 4, 2-point lines; at least 36 wide.
    static let graphMinimum: CGFloat = 36
    static let laneStart: CGFloat = 8
    static let laneGap: CGFloat = 14
    static let nodeRadius: CGFloat = 4
    static let lineWidth: CGFloat = 2
    /// The widest graph before lanes are clipped.
    static let graphMaximum: CGFloat = 160
    /// Curves between lanes bend over this much of the row.
    static let curveBend: CGFloat = 8
    /// Ref chips: `padding: 0 6px`, 16 tall, 4-point corners, 8 apart.
    static let chipPadding: CGFloat = 6
    static let chipHeight: CGFloat = 18
    static let chipGap: CGFloat = 8
    /// Least text width a chip keeps; a narrower room hides the chip instead of showing "…".
    static let chipMinimumText: CGFloat = 30
}

/// A ref shown as a chip after a commit message: `main`, `origin & feature/x`, `v1.0`.
struct RefChip: Hashable {
    var text: String
    var color: RGBA

    /// Chips for the refs of a commit; a local branch and its remote twin share one chip.
    ///
    /// - Parameters:
    ///   - refs: The commit's refs in git's order.
    ///   - remotes: Names of the remotes, to split remote branch names.
    /// - Returns: The chips in git's order.
    static func chips(for refs: [Ref], remotes: [String]) -> [RefChip] {
        let remoteRefs = refs.filter { $0.kind == .remote }.map { GitText.remoteBranch($0.name, remotes: remotes) }
        let localNames = Set(refs.filter { $0.kind == .local }.map(\.name))
        // A remote branch whose local twin is on the same commit is told by the shared chip.
        let twins = remoteRefs.filter { !$0.remote.isEmpty && localNames.contains($0.branch) }
        let used = Set(twins.map { "\($0.remote)/\($0.branch)" })
        var result: [RefChip] = []
        for ref in refs {
            switch ref.kind {
            case .head where ref.name == "HEAD":
                result.append(RefChip(text: "HEAD", color: Theme.Color.accentText))
            case .head, .local:
                let twin = twins.first { $0.branch == ref.name }
                if let twin, ref.kind == .local {
                    result.append(RefChip(text: "\(twin.remote) & \(ref.name)", color: Theme.Color.statusRemote))
                } else {
                    result.append(RefChip(text: ref.name, color: Theme.Color.accentText))
                }
            case .remote where !used.contains(ref.name):
                result.append(RefChip(text: ref.name, color: Theme.Color.statusRemote))
            case .remote:
                continue
            case .tag:
                result.append(RefChip(text: ref.name, color: Theme.Color.statusWaiting))
            }
        }
        return result
    }
}

/// The commits of the log with their graph, drawn row by row for the visible part only.
final class GitLogTable: NSView {
    var onSelect: ((String) -> Void)?
    private var commits: [Commit] = []
    private var graph: [GraphRow] = []
    private var chips: [[RefChip]] = []
    private var remotes: [String] = []
    private var selectedHash: String?
    private var graphWidth = LogTableMetrics.graphMinimum

    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { true }

    /// Shows commits; `graph` is empty when the filters cut the history and only dots are drawn.
    func show(commits: [Commit], graph: [GraphRow], remotes: [String], selected: String?) {
        let changed = commits != self.commits || graph != self.graph || remotes != self.remotes
        self.commits = commits
        self.graph = graph
        self.remotes = remotes
        selectedHash = selected
        if changed {
            chips = commits.map { RefChip.chips(for: $0.refs, remotes: remotes) }
            let lanes = graph.map(\.width).max() ?? 1
            graphWidth = min(
                LogTableMetrics.graphMaximum,
                max(
                    LogTableMetrics.graphMinimum,
                    LogTableMetrics.laneStart * 2 + CGFloat(lanes - 1) * LogTableMetrics.laneGap
                )
            )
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
        guard let index = commits.firstIndex(where: { $0.hash == selectedHash }) else { return }
        scrollToVisible(rowRect(index))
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
        let isSelected = commit.hash == selectedHash
        if isSelected {
            Theme.Color.surfaceSelected.nsColor.setFill()
            rect.fill()
        }
        drawGraph(index: index, in: rect)
        typealias Dims = LogTableMetrics
        let dateX = rect.maxX - Dims.rightPadding - Dims.dateWidth
        let authorX = dateX - Dims.columnGap - Dims.authorWidth
        let messageX = rect.minX + Dims.leftPadding + graphWidth + Dims.columnGap
        let meta = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        let messageColor =
            isSelected
            ? Theme.Color.textPrimary : (commit.parents.count > 1 ? Theme.Color.textMuted : Theme.Color.textBody)
        let messageRight = authorX - Dims.columnGap
        let subject = GitFormat.text(commit.subject, Typography.row, messageColor)
        let used = drawText(subject, in: messageX..<max(messageX, messageRight), row: rect)
        var chipX = messageX + used + Dims.chipGap
        for chip in chips[index] where chipX < messageRight {
            chipX += drawChip(chip, x: chipX, maxX: messageRight, row: rect) + Dims.chipGap
        }
        let author = GitFormat.text(commit.author, DesignTokens.Text.small.nsFont, meta)
        _ = drawText(author, in: authorX..<authorX + Dims.authorWidth, row: rect)
        let date = GitFormat.text(GitFormat.date(commit.date), DesignTokens.Text.monoSmall.nsFont, meta)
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

    private func drawChip(_ chip: RefChip, x: CGFloat, maxX: CGFloat, row: NSRect) -> CGFloat {
        typealias Dims = LogTableMetrics
        let font = DesignTokens.Text.monoSmall.nsFont
        let textWidth = ceil((chip.text as NSString).size(withAttributes: [.font: font]).width)
        let width = min(textWidth + Dims.chipPadding * 2, maxX - x)
        // A chip squeezed down to a bare "…" says nothing: leave it out; the details panel lists the refs.
        guard width >= min(textWidth, Dims.chipMinimumText) + Dims.chipPadding * 2 else { return 0 }
        let box = NSRect(x: x, y: row.minY + (row.height - Dims.chipHeight) / 2, width: width, height: Dims.chipHeight)
        let radius = DesignTokens.Radius.xs
        let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        Theme.Color.borderControl.nsColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        let text = GitFormat.text(chip.text, font, chip.color)
        _ = drawText(text, in: x + Dims.chipPadding..<box.maxX - Dims.chipPadding, row: row)
        return width
    }

    private func laneX(_ lane: Int, in row: NSRect) -> CGFloat {
        row.minX + LogTableMetrics.leftPadding + LogTableMetrics.laneStart + CGFloat(lane) * LogTableMetrics.laneGap
    }

    private func drawGraph(index: Int, in row: NSRect) {
        typealias Dims = LogTableMetrics
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: NSRect(x: row.minX, y: row.minY, width: Dims.leftPadding + graphWidth, height: row.height))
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
        for line in cell.lines {
            let x = laneX(line.lane, in: row)
            let path = CGMutablePath()
            switch line.kind {
            case .through:
                path.move(to: CGPoint(x: x, y: row.minY))
                path.addLine(to: CGPoint(x: x, y: row.maxY))
            case .intoNode:
                path.move(to: CGPoint(x: x, y: row.minY))
                if x == nodeX {
                    path.addLine(to: CGPoint(x: nodeX, y: centerY))
                } else {
                    path.addCurve(
                        to: CGPoint(x: nodeX, y: centerY),
                        control1: CGPoint(x: x, y: row.minY + Dims.curveBend),
                        control2: CGPoint(x: nodeX, y: row.minY + Dims.curveBend)
                    )
                }
            case .outOfNode:
                path.move(to: CGPoint(x: nodeX, y: centerY))
                if x == nodeX {
                    path.addLine(to: CGPoint(x: x, y: row.maxY))
                } else {
                    path.addCurve(
                        to: CGPoint(x: x, y: row.maxY),
                        control1: CGPoint(x: nodeX, y: row.maxY - Dims.curveBend),
                        control2: CGPoint(x: x, y: row.maxY - Dims.curveBend)
                    )
                }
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

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let index = Int(point.y / LogTableMetrics.row)
        guard commits.indices.contains(index) else { return }
        onSelect?(commits[index].hash)
    }

    override func keyDown(with event: NSEvent) {
        let down: UInt16 = 125
        let up: UInt16 = 126
        guard event.keyCode == down || event.keyCode == up, !commits.isEmpty else {
            super.keyDown(with: event)
            return
        }
        let current = commits.firstIndex { $0.hash == selectedHash } ?? -1
        let next = max(0, min(commits.count - 1, current + (event.keyCode == down ? 1 : -1)))
        onSelect?(commits[next].hash)
        scrollToVisible(rowRect(next))
    }
}
