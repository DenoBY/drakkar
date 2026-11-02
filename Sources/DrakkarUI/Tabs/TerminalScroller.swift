import AppKit
import DrakkarCore
import DrakkarTerminal

/// The strip of the scroller over a terminal.
enum TerminalScrollerMetrics {
    /// The terminal's right padding (`window-padding-x`), so it takes no column.
    static let width = DesignTokens.Space.Base.s12
}

/// Where the knob of a terminal's scroller is, from the rows libghostty reports.
struct TerminalScrollerGeometry: Equatable {
    let bar: TerminalScrollbar
    /// The length of the track in points.
    let track: CGFloat

    /// The scroller's geometry for these rows.
    var scroller: ScrollerGeometry {
        ScrollerGeometry(track: track, proportion: proportion, position: position)
    }

    /// The screen's share of all rows, 1 when there is nothing to scroll.
    var proportion: CGFloat {
        bar.total > 0 ? CGFloat(bar.length) / CGFloat(bar.total) : 1
    }

    /// Where the screen is in the output.
    var position: Double {
        lastTopRow > 0 ? Double(min(bar.offset, lastTopRow)) / Double(lastTopRow) : 0
    }

    /// Whether there is more output than fits on screen.
    var isScrollable: Bool { scroller.isScrollable }

    /// The knob's length.
    var knobLength: CGFloat { scroller.knobLength }

    /// The knob's distance from the top of the track.
    var knobTop: CGFloat { scroller.knobStart }

    /// The row to put at the top of the screen for `position`.
    func row(position: Double) -> Int {
        Int((position * Double(lastTopRow)).rounded())
    }

    /// The row to put at the top of the screen for the knob at `top`.
    func row(knobTop top: CGFloat) -> Int {
        row(position: scroller.position(knobStart: top))
    }

    /// The row to put at the top of the screen so the screen is centred on the track at `point`.
    func row(centredOn point: CGFloat) -> Int {
        row(position: scroller.position(centredOn: point))
    }

    /// The top row of the screen at the bottom of the output.
    private var lastTopRow: Int {
        max(0, bar.total - bar.length)
    }
}

/// The scroller over a terminal's right padding.
///
/// It shows where the screen is in the scrollback, drags the screen by its knob and jumps it by a click on the
/// track. It shows for the user's scrolls, never for output the program prints.
package final class TerminalScroller: ChromeScroller {
    /// Puts the row at the top of the screen.
    var onScrollToRow: ((Int) -> Void)?
    /// Takes the wheel over the scroller, which scrolls the terminal.
    var onWheel: ((NSEvent) -> Void)?

    private var bar: TerminalScrollbar?
    private var lastSentRow: Int?

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Takes the terminal's new position; `byUser` shows the scroller for a moment.
    func update(_ new: TerminalScrollbar?, byUser: Bool) {
        // libghostty reports nearly every frame while a program prints; most reports change nothing here.
        guard new != bar || byUser else { return }
        bar = new
        let geometry = TerminalScrollerGeometry(
            bar: new ?? TerminalScrollbar(total: 0, offset: 0, length: 0),
            track: 0
        )
        knobProportion = geometry.proportion
        doubleValue = geometry.position
        if byUser { noteUserScrolled() }
    }

    override package func scrollWheel(with event: NSEvent) {
        onWheel?(event)
    }

    override func beginMoves() {
        lastSentRow = nil
    }

    override func move(to position: Double) {
        guard let bar else { return }
        let row = TerminalScrollerGeometry(bar: bar, track: 0).row(position: position)
        guard row != lastSentRow else { return }
        lastSentRow = row
        onScrollToRow?(row)
    }
}
