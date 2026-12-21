import AppKit
import DrakkarCore

/// − 100% + │ Fit 1:1: the zoom group floating at the top right of the picture viewer, in the style
/// of Markdown's Editor | Split | Preview.
///
/// Fit and 1:1 light while the zoom equals them; − and + go grey at the ends of the scale.
final class ZoomControl: SegmentTrack {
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

    private let zoomOut = ZoomControl.button(Segment(icon: .minus, named: "Zoom out"))
    private let zoomIn = ZoomControl.button(Segment(icon: .plus, named: "Zoom in"))
    private let fit = ZoomControl.button(Segment("Fit"))
    private let actualSize = ZoomControl.button(Segment("1:1"))
    private let percent = TextLabel("100%", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let divider = Surface(background: Theme.Color.borderDivider)

    private static func button(_ segment: Segment) -> SegmentedControl.SegmentButton {
        SegmentedControl.SegmentButton(segment: segment, size: .floating, role: .button)
    }

    init() {
        super.init(size: .floating)
        percent.alignment = .center
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Zoom")
        actualSize.accessibilityName = "Actual size"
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
        fit.isSelected = fits
        actualSize.isSelected = abs(scale - 1) < 0.0001
        if self.fitsWidth != fitsWidth || fit.toolTip == nil {
            self.fitsWidth = fitsWidth
            fit.accessibilityName = fitsWidth ? "Fit width" : "Fit"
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
        let widths = segmentWidths
        let width = widths.reduce(0, +) + CGFloat(widths.count - 1) * size.gap + Dims.zoomDividerMargin * 2
        return NSSize(width: width + size.edge * 2, height: size.height)
    }

    /// −, the percent, +, the divider, Fit and 1:1, left to right.
    private var segmentWidths: [CGFloat] {
        [
            zoomOut.fittingWidth, FilesMetrics.zoomPercentWidth, zoomIn.fittingWidth, 1,
            fit.fittingWidth, actualSize.fittingWidth,
        ]
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let edge = size.edge
        let height = size.segmentHeight
        var x = edge
        for (view, width) in zip([zoomOut, percent, zoomIn, divider, fit, actualSize] as [NSView], segmentWidths) {
            if view === divider {
                x += Dims.zoomDividerMargin
                let y = edge + ((height - Dims.zoomDividerHeight) / 2).rounded()
                view.frame = NSRect(x: x, y: y, width: width, height: Dims.zoomDividerHeight)
                x += width + Dims.zoomDividerMargin + size.gap
            } else if view === percent {
                place(percent, x: x, top: edge, height: height, width: width)
                x += width + size.gap
            } else {
                view.frame = segmentFrame(x: x, width: width)
                x += width + size.gap
            }
        }
    }
}
