import AppKit

/// A stretch of changed rows in document coordinates.
package struct DiffChangeSpan: Sendable, Hashable {
    package var change: DiffChange
    package var top: CGFloat
    package var bottom: CGFloat

    package init(change: DiffChange, top: CGFloat, bottom: CGFloat) {
        self.change = change
        self.top = top
        self.bottom = bottom
    }

    /// Merges runs of rows with the same change into spans.
    package static func spans(rows: [DiffRow], layout: DiffLayout) -> [DiffChangeSpan] {
        var spans: [DiffChangeSpan] = []
        for (index, row) in rows.enumerated() {
            guard let change = row.line?.change else { continue }
            let top = layout.top(of: index)
            let bottom = top + layout.height(of: index)
            if let last = spans.last, last.change == change, last.bottom == top {
                spans[spans.count - 1].bottom = bottom
            } else {
                spans.append(DiffChangeSpan(change: change, top: top, bottom: bottom))
            }
        }
        return spans
    }

    /// Where the span sits on a map of `mapHeight`.
    ///
    /// A document shorter than the map is not stretched, so each mark sits right beside
    /// its rows; a longer one is scaled down to fit.
    package func mapRect(documentHeight: CGFloat, mapHeight: CGFloat, minimumHeight: CGFloat) -> ClosedRange<CGFloat> {
        let scale = documentHeight > mapHeight && documentHeight > 0 ? mapHeight / documentHeight : 1
        let start = top * scale
        return start...max(start + minimumHeight, bottom * scale)
    }
}

/// The column beside the diff that shows where the changes are; a click scrolls there.
final class DiffChangeMapView: NSView {
    private let metrics: DiffMetrics
    var spans: [DiffChangeSpan] = [] {
        didSet { needsDisplay = true }
    }
    var documentHeight: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    /// Called with the document y a click points at.
    var onClick: ((CGFloat) -> Void)?

    init(metrics: DiffMetrics) {
        self.metrics = metrics
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        bounds.fill()
        Theme.Color.borderDivider.nsColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        // Removals have no rows of their own and are the easiest to miss, so they are drawn last, on top.
        for change in [DiffChange.added, .modified, .removed] {
            Self.color(change).setFill()
            for span in spans where span.change == change {
                let range = span.mapRect(
                    documentHeight: documentHeight,
                    mapHeight: bounds.height,
                    minimumHeight: metrics.changeMapMinimumMark
                )
                let x = 1 + metrics.changeMapInset
                NSRect(
                    x: x,
                    y: range.lowerBound,
                    width: bounds.width - x - metrics.changeMapInset,
                    height: range.upperBound - range.lowerBound
                )
                .fill()
            }
        }
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let scale = documentHeight > bounds.height && bounds.height > 0 ? documentHeight / bounds.height : 1
        onClick?(point.y * scale)
    }

    private static func color(_ change: DiffChange) -> NSColor {
        switch change {
        case .added: Theme.Color.statusDone.nsColor
        case .modified: Theme.Color.statusWorking.nsColor
        case .removed: Theme.Color.statusError.nsColor
        }
    }
}
