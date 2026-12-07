import AppKit
import DrakkarCore
import DrakkarModel
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("A place row with its one tab folded into it: the note, the context meter beside the chip")
struct OneTabRowTests {
    private func row(
        name: String = "develop",
        note: String,
        context: Int? = 61,
        diff: (additions: Int, deletions: Int)? = (12, 3),
        width: CGFloat = 280
    ) -> WorkspaceRowView {
        var content = WorkspaceRowContent(
            name: name,
            note: note,
            status: .working,
            noteColor: Theme.Color.textMuted,
            isCurrent: false,
            diff: diff
        )
        content.context = context.flatMap(ContextMeter.init(percent:))
        let row = WorkspaceRowView()
        row.show(content)
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.height)
        row.layoutSubtreeIfNeeded()
        return row
    }

    private func label(_ text: String, in row: NSView) -> NSTextField? {
        row.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == text && !$0.isHidden }
    }

    private func meter(in row: NSView) -> ContextMeterView? {
        row.subviews.compactMap { $0 as? ContextMeterView }.first { !$0.isHidden }
    }

    private func chip(in row: NSView) -> DiffStatChip? {
        row.subviews.compactMap { $0 as? DiffStatChip }.first { !$0.isHidden }
    }

    /// The bar of `meter`: its first subview, hidden when the share stands alone.
    private func showsBar(_ meter: ContextMeterView) -> Bool {
        meter.subviews.first?.isHidden == false
    }

    @Test("The meter keeps the row's height and stands level with the chip, 8 before it")
    func meterBeforeChip() throws {
        let row = row(note: "uncommitted")
        #expect(row.height == Metrics.workspaceRowHeight)
        let meter = try #require(meter(in: row))
        let chip = try #require(chip(in: row))
        #expect(showsBar(meter))
        #expect(meter.frame.maxX == chip.frame.minX - SidebarGridMetrics.countsGap)
        #expect(abs(meter.frame.midY - chip.frame.midY) < 0.5)
        let name = try #require(label("develop", in: row))
        #expect(name.frame.maxX <= meter.frame.minX)
    }

    @Test("Without the chip the meter ends on the status column's right edge")
    func meterAtEdge() throws {
        let row = row(note: "", diff: nil)
        let meter = try #require(meter(in: row))
        #expect(meter.frame.maxX == 280 - SidebarGridMetrics.rightPadding)
        #expect(abs(meter.frame.midY - row.bounds.midY) < 0.5)
    }

    @Test("With nothing to say the row is the name alone, in its middle; a note puts the name above it")
    func oneLine() throws {
        let alone = try #require(label("develop", in: row(note: "")))
        #expect(abs(alone.frame.midY - Metrics.workspaceRowHeight / 2) < 0.5)
        let withNote = row(note: "uncommitted")
        let name = try #require(label("develop", in: withNote))
        let note = try #require(label("uncommitted", in: withNote))
        #expect(name.frame.midY < Metrics.workspaceRowHeight / 2)
        #expect(note.frame.minY >= name.frame.maxY - 0.5)
    }

    @Test("A narrowing sidebar takes the bar, then the share, then cuts the name, as on a tab row; the chip stays")
    func givesWay() throws {
        let name = "feature-checkout"
        let bar = ContextMeterMetrics.barWidth + ContextMeterMetrics.textGap
        let font = DesignTokens.Text.bodyStrong.nsFont
        let threeLetters = TextLabel("fea", font: font, color: Theme.Color.textBody).fittingWidth
        // Without the meter the name gains the 2 between the chip's gap of 6 and the meter's of 8.
        let slack: CGFloat = 2
        var seen: [MeterFit] = []
        for width in stride(from: 320, through: 100, by: -1) {
            let row = row(name: name, note: "uncommitted", width: CGFloat(width))
            let chip = try #require(chip(in: row))
            #expect(chip.frame.maxX == CGFloat(width) - SidebarGridMetrics.rightPadding)
            let shown = meter(in: row)
            let fit: MeterFit = shown.map { showsBar($0) ? .whole : .share } ?? .hidden
            if seen.last != fit { seen.append(fit) }
            let label = try #require(label(name, in: row))
            let shownName = label.frame.width
            let isWhole = shownName >= label.fittingSize.width
            if let shown { #expect(label.frame.maxX <= shown.frame.minX) }
            switch fit {
            case .whole:
                // The bar stays while going would not show the name whole.
                #expect(isWhole || shownName + bar < label.fittingSize.width)
            case .share:
                // The share stands alone when that shows the name whole, or the bar would leave under three letters.
                #expect(isWhole || shownName - bar < threeLetters)
            case .hidden:
                let share = (meter(in: self.row(name: name, note: "", width: 500))?.frame.width ?? 0) - bar
                #expect(shownName - slack - share - SidebarGridMetrics.countsGap < threeLetters)
                #expect(row.toolTip == "Context 61% full")
            }
        }
        #expect(seen.first == .whole && seen.last == .hidden && seen.contains(.share))
    }
}
