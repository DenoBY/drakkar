import AppKit
import DrakkarCore

/// − 100% + │ Fit 1:1: the zoom group floating at the top right of the picture viewer, in the style
/// of Markdown's Editor | Split | Preview.
///
/// Fit and 1:1 light while the zoom equals them; − and + go grey at the ends of the scale.
final class ZoomControl: Surface {
    /// Runs when a segment is pressed.
    var onPress: ((Action) -> Void)?
    /// The user's keymap, read for the tooltips' shortcuts as the pointer comes in.
    var keymap: () -> [String: String] = { [:] }
    private var fitsWidth = false

    /// What a segment does.
    enum Action {
        case zoomOut
        case zoomIn
        case fit
        case actualSize
    }

    private let zoomOut = ChromeSegment(icon: .minus)
    private let zoomIn = ChromeSegment(icon: .plus)
    private let fit = ChromeSegment(title: "Fit")
    private let actualSize = ChromeSegment(title: "1:1")
    private let percent = TextLabel("100%", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let divider = Surface(background: Theme.Color.borderDivider)

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.md
        )
        percent.alignment = .center
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Zoom")
        zoomOut.setAccessibilityLabel("Zoom out")
        zoomIn.setAccessibilityLabel("Zoom in")
        actualSize.setAccessibilityLabel("Actual size")
        actualSize.toolTip = "Actual size"
        for (segment, action) in [(zoomOut, Action.zoomOut), (zoomIn, .zoomIn), (fit, .fit), (actualSize, .actualSize)]
        {
            segment.onPress = { [weak self] in self?.onPress?(action) }
        }
        [zoomOut, percent, zoomIn, divider, fit, actualSize].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the scale and which segments light or can be pressed.
    ///
    /// - Parameters:
    ///   - scale: The scale shown, 1 for 100%.
    ///   - fits: True while the zoom follows the view.
    ///   - fitsWidth: True for a PDF, which fits its width.
    func show(scale: CGFloat, fits: Bool, fitsWidth: Bool) {
        let text = PictureZoom.percent(scale)
        if percent.stringValue != text { percent.stringValue = text }
        zoomOut.isEnabled = scale > PictureZoom.smallest + 0.0001
        zoomIn.isEnabled = scale < PictureZoom.largest - 0.0001
        fit.isLit = fits
        actualSize.isLit = abs(scale - 1) < 0.0001
        if self.fitsWidth != fitsWidth || fit.toolTip == nil {
            self.fitsWidth = fitsWidth
            fit.setAccessibilityLabel(fitsWidth ? "Fit width" : "Fit")
            updateHints()
        }
    }

    /// Names the keys in the tooltips as Settings › Keymap has them now.
    private func updateHints() {
        let keymap = keymap()
        zoomOut.toolTip = Self.hint("Zoom out", .zoomOut, keymap)
        zoomIn.toolTip = Self.hint("Zoom in", .zoomIn, keymap)
        fit.toolTip = Self.hint(fitsWidth ? "Fit width" : "Fit", .fit, keymap)
    }

    // The keys may change in Settings › Keymap while the group shows: the tooltips read them as the
    // pointer comes in, before any of them shows.
    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        updateHints()
    }

    private static func hint(_ name: String, _ command: ViewerZoomCommand, _ keymap: [String: String]) -> String {
        Keymap.keys(of: command, in: keymap).map { "\(name) (\($0))" } ?? name
    }

    override var fittingSize: NSSize {
        typealias Dims = FilesMetrics
        let edge = Dims.markdownSwitchInset + borderWidth
        let widths = segmentWidths
        let width =
            widths.reduce(0, +) + CGFloat(widths.count - 1) * Dims.markdownSwitchInset
            + Dims.zoomDividerMargin * 2
        return NSSize(width: width + edge * 2, height: Dims.markdownSegmentHeight + edge * 2)
    }

    /// −, the percent, +, the divider, Fit and 1:1, left to right.
    private var segmentWidths: [CGFloat] {
        typealias Dims = FilesMetrics
        return [
            Dims.markdownSegmentWidth, Dims.zoomPercentWidth, Dims.markdownSegmentWidth, 1,
            fit.fittingWidth, actualSize.fittingWidth,
        ]
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let edge = Dims.markdownSwitchInset + borderWidth
        let height = Dims.markdownSegmentHeight
        var x = edge
        for (view, width) in zip([zoomOut, percent, zoomIn, divider, fit, actualSize] as [NSView], segmentWidths) {
            if view === divider {
                x += Dims.zoomDividerMargin
                let y = edge + ((height - Dims.zoomDividerHeight) / 2).rounded()
                view.frame = NSRect(x: x, y: y, width: width, height: Dims.zoomDividerHeight)
                x += width + Dims.zoomDividerMargin + Dims.markdownSwitchInset
            } else if view === percent {
                place(percent, x: x, top: edge, height: height, width: width)
                x += width + Dims.markdownSwitchInset
            } else {
                view.frame = NSRect(x: x, y: edge, width: width, height: height)
                x += width + Dims.markdownSwitchInset
            }
        }
    }
}
