import AppKit
import DrakkarCore

/// Icons of the Git boards that the shared ``Icon`` set does not have, as SVG paths on a 24-point grid.
enum GitIcon: CaseIterable {
    case chevronLeft, chevronRight, user, clock, calendar, list, check, folder, file, branch, star, tag, commit, copy

    /// Path data from `CommitDiff.dc.html` and `BranchActions.dc.html`.
    var pathData: String {
        switch self {
        case .chevronLeft: "m15 6-6 6 6 6"
        case .chevronRight: "m9 6 6 6-6 6"
        case .user: "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21a8 8 0 0 1 16 0"
        case .clock: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 7v5l3 2"
        case .calendar: "M4 6a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v13a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2zM4 10h16M9 2v4M15 2v4"
        case .list: "M4 6h16M4 12h16M4 18h16"
        case .check: "m5 12 5 5 9-10"
        case .folder: Icon.folder.pathData
        case .file: Icon.file.pathData
        case .branch: Icon.branch.pathData
        case .star: Icon.star.pathData
        case .tag: "M20 12l-8 8-9-9V3h8zM7.5 7.5h.01"
        case .commit: Icon.commit.pathData
        case .copy: "M9 9h11v11H9zM5 15V6a2 2 0 0 1 2-2h9"
        }
    }

    /// Stroke width on the 24-point grid, as the boards draw each icon.
    var strokeWidth: CGFloat {
        switch self {
        case .chevronLeft, .chevronRight: 2.2
        case .check: 2.4
        default: Metrics.iconStroke
        }
    }

    var path: CGPath {
        Self.paths[self] ?? CGMutablePath()
    }

    private static let paths: [GitIcon: CGPath] = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, SVGPath.path($0.pathData)) }
    )
}

/// Draws a ``GitIcon`` at a size and colour.
final class GitIconView: NSView {
    var icon: GitIcon {
        didSet { needsDisplay = true }
    }
    var color: RGBA {
        didSet { needsDisplay = true }
    }
    var fill: RGBA? {
        didSet { needsDisplay = true }
    }

    init(_ icon: GitIcon, color: RGBA = Theme.Color.textMuted, fill: RGBA? = nil) {
        self.icon = icon
        self.color = color
        self.fill = fill
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let grid: CGFloat = 24
        let scale = min(bounds.width, bounds.height) / grid
        context.saveGState()
        context.translateBy(x: (bounds.width - grid * scale) / 2, y: (bounds.height - grid * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        if let fill {
            context.addPath(icon.path)
            context.setFillColor(fill.nsColor.cgColor)
            context.fillPath()
        }
        context.addPath(icon.path)
        context.setStrokeColor(color.nsColor.cgColor)
        context.setLineWidth(icon.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }
}
