import AppKit
import DrakkarCore

/// The definition enclosing the top of the diff, pinned above the rows like an IDE's sticky line.
final class DiffStickyHeaderView: NSView {
    private let metrics: DiffMetrics
    private let renderer: DiffLineRenderer
    var columns: DiffColumns
    var syntaxColors = DiffSyntaxColors.none
    /// The definition shown; the view hides itself when it is `nil`.
    var definition: DiffScopes.Definition? {
        didSet {
            guard definition != oldValue else { return }
            prepared = nil
            isHidden = definition == nil
            needsDisplay = true
        }
    }
    /// Horizontal scroll of the rows, so the code lines up with theirs; the number stays put, as their
    /// gutter does.
    var scrollX: CGFloat = 0 {
        didSet { needsDisplay = scrollX != oldValue }
    }
    /// Called when the header is clicked, to scroll to the definition.
    var onClick: ((DiffScopes.Definition) -> Void)?

    private var prepared: DiffLineRenderer.Line?

    init(metrics: DiffMetrics, renderer: DiffLineRenderer, columns: DiffColumns) {
        self.metrics = metrics
        self.renderer = renderer
        self.columns = columns
        super.init(frame: .zero)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Drops the prepared line after the colours or columns change.
    func invalidate() {
        prepared = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let definition, let context = NSGraphicsContext.current?.cgContext else { return }
        Theme.Color.surfaceChrome.nsColor.setFill()
        bounds.fill()
        let code =
            prepared
            ?? renderer.line(
                definition.text,
                color: Theme.Color.textTerminal.nsColor,
                tokens: syntaxColors.tokens(for: .new(definition.line)),
                highlights: []
            )
        prepared = code
        context.saveGState()
        // The code passes under the number, as the rows' code passes under their gutter.
        context.clip(to: bounds.divided(atDistance: columns.codeX, from: .minXEdge).remainder)
        context.translateBy(x: -scrollX, y: 0)
        renderer.draw(code, x: columns.codeX, row: 0..<metrics.rowHeight, baseline: metrics.baseline, in: context)
        context.restoreGState()
        let number = String(definition.line) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: metrics.codeFont, .foregroundColor: Theme.Color.textFaint.nsColor,
        ]
        let x = columns.newNumberRight - CGFloat(number.length) * metrics.advance
        number.draw(at: NSPoint(x: x, y: metrics.baseline - metrics.codeFont.ascender), withAttributes: attributes)
        Theme.Color.borderDivider.nsColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseDown(with event: NSEvent) {
        if let definition {
            onClick?(definition)
        }
    }
}
