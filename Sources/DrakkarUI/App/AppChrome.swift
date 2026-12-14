import AppKit
import DrakkarCore
import DrakkarState

/// Sizes shared by the app windows (Welcome, Settings): a 40-point title bar with the title
/// centred, a 28-point status bar.
package enum AppChromeMetrics {
    /// The status bar under Welcome and Settings: `min-height: 28px`.
    package static let statusBarHeight: CGFloat = DesignTokens.Space.s28
    /// Window buttons: 12-point circles.
    package static let trafficLight: CGFloat = 12
    /// Gap between items of the status bar: `gap: 20px`.
    static let statusGap: CGFloat = DesignTokens.Space.s20
}

/// The title bar of an app window: traffic lights on the left, the title in the middle.
package final class AppTitleBar: Surface {
    private let title: TextLabel

    /// Creates a bar with `title` in semibold primary text.
    package init(title: String) {
        self.title = TextLabel(
            title,
            font: DesignTokens.Text.title.resized(to: DesignTokens.Text.body.size),
            color: Theme.Color.textPrimary
        )
        self.title.alignment = .center
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.bottom]
        addSubview(self.title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        let room = Metrics.trafficLightInset * 2 + Metrics.trafficLightSpacing * 2 + AppChromeMetrics.trafficLight
        place(title, x: room, height: bounds.height - 1, width: max(0, bounds.width - room * 2))
        positionTrafficLights()
    }

    /// Centres the window buttons in the bar, 16 points from the left edge.
    package func positionTrafficLights() {
        AppWindow.positionTrafficLights(
            of: window,
            barHeight: DesignTokens.Size.titlebar,
            inset: Metrics.trafficLightInset
        )
    }

    override package func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            TitleBarDoubleClick.perform(on: window)
        } else {
            window?.performDrag(with: event)
        }
    }
}

/// The status bar at the bottom of an app window: mono captions left, one on the right, then the corner of background
/// activities.
package final class AppStatusBar: Surface {
    private var left: [TextLabel] = []
    private var leading: [NSView] = []
    private let right = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var tasks: ActivityCorner?

    /// Creates an empty bar.
    package init() {
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        addSubview(right)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the background activities of `center` in the corner, last on the right.
    package func showActivities(of center: ActivityCenter) {
        tasks?.removeFromSuperview()
        let tasks = ActivityCorner(center: center)
        self.tasks = tasks
        addSubview(tasks)
        needsLayout = true
    }

    /// Shows `items` on the left and `trailing` on the right.
    ///
    /// - Parameters:
    ///   - items: The captions.
    ///   - trailing: The text on the right.
    ///   - leadingViews: What goes before the captions, such as links; each as wide as it fits.
    package func show(_ items: [NSAttributedString], trailing: String, leadingViews: [NSView] = []) {
        leading.forEach { $0.removeFromSuperview() }
        leading = leadingViews
        leading.forEach(addSubview)
        left.forEach { $0.removeFromSuperview() }
        left = items.map { text in
            let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
            label.attributedStringValue = text
            addSubview(label)
            return label
        }
        right.stringValue = trailing
        needsLayout = true
    }

    /// A caption in the bar's style, with an optional coloured `●` in front.
    package static func item(_ text: String, dot: RGBA? = nil) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        let result = NSMutableAttributedString()
        if let dot {
            result.append(NSAttributedString(string: "● ", attributes: [.font: font, .foregroundColor: dot.nsColor]))
        }
        result.append(
            NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        return result
    }

    override package func layout() {
        super.layout()
        let inset = DesignTokens.Space.s16
        let height = bounds.height
        let barRight = bounds.width - inset
        let tasksStart = tasks.map { $0.place(atRight: barRight, height: height + 1) } ?? barRight
        // A label's frame reaches half its inset past its text.
        let rightEdge =
            tasksStart < barRight ? tasksStart - AppChromeMetrics.statusGap + DesignTokens.Space.s2 : barRight
        let rightWidth = right.fittingWidth
        place(right, x: rightEdge - rightWidth, top: 1, height: height - 1, width: rightWidth)
        var x = inset
        for view in leading {
            let size = view.fittingSize
            let fitted = min(size.height, height - 1)
            view.frame = NSRect(x: x, y: 1 + (height - 1 - fitted) / 2, width: size.width, height: fitted)
            x += size.width
        }
        if !leading.isEmpty { x += AppChromeMetrics.statusGap }
        for label in left {
            let width = min(label.fittingWidth, max(0, rightEdge - rightWidth - x))
            place(label, x: x, top: 1, height: height - 1, width: width)
            x += width + AppChromeMetrics.statusGap
        }
    }
}

/// An icon drawn from SVG path data on the 24-point grid, for icons only the app screens use.
package final class PathIconView: NSView {
    /// The warning triangle of LOST WITH IT.
    static let warning = "M12 4 2.5 20h19zM12 10v4M12 17v.5"
    /// The fork of an agent's copy in the Delete plan.
    static let fork =
        "M8 5a2 2 0 1 1-4 0 2 2 0 0 1 4 0M20 5a2 2 0 1 1-4 0 2 2 0 0 1 4 0M14 19a2 2 0 1 1-4 0 2 2 0 0 1 4 0"
        + "M6 7v1a4 4 0 0 0 4 4h4a4 4 0 0 0 4-4V7M12 12v5"

    private let path: CGPath
    private let size: CGFloat
    private let lineWidth: CGFloat
    /// Stroke colour.
    package var color: RGBA {
        didSet { needsDisplay = true }
    }

    /// Creates an icon `size` points square.
    package init(_ data: String, size: CGFloat, color: RGBA, lineWidth: CGFloat = Metrics.iconStroke) {
        path = SVGPath.path(data)
        self.color = color
        self.size = size
        self.lineWidth = lineWidth
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: size, height: size)
    }

    override package var fittingSize: NSSize { intrinsicContentSize }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // Centred: a dialog row gives the icon a column wider than it is.
        let scale = min(bounds.width, bounds.height) / 24
        context.translateBy(x: (bounds.width - 24 * scale) / 2, y: (bounds.height - 24 * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        context.addPath(path)
        context.setStrokeColor(color.nsColor.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }
}

/// The Drakkar mark from `assets/mark.svg`: the hull in accent, the prompt in primary text.
package final class MarkView: NSView {
    /// The mark's own box in SVG units (`viewBox="4 12 56 40"`).
    private static let box = CGRect(x: 4, y: 12, width: 56, height: 40)
    private static let stroke: CGFloat = 5
    private static let hull = SVGPath.path(
        "M7 32C7 39 12 42 18 42H26C29 42 31 44 32 48C33 44 35 42 38 42H46C52 42 57 39 57 32"
    )
    private static let prompt = SVGPath.path("M21 16L32 24L21 32")
    private static let cursor = CGPath(
        roundedRect: CGRect(x: 35, y: 29, width: 10, height: 4.4),
        cornerWidth: 1.4,
        cornerHeight: 1.4,
        transform: nil
    )

    /// Draws every stroke and the cursor in this one colour instead of accent and primary text.
    package var tint: RGBA? {
        didSet { needsDisplay = true }
    }

    override package var isFlipped: Bool { true }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let hullColor = (tint ?? Theme.Color.accent).nsColor.cgColor
        let promptColor = (tint ?? Theme.Color.textPrimary).nsColor.cgColor
        let box = Self.box
        let scale = min(bounds.width / box.width, bounds.height / box.height)
        context.translateBy(x: (bounds.width - box.width * scale) / 2, y: (bounds.height - box.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.setLineWidth(Self.stroke)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(Self.hull)
        context.setStrokeColor(hullColor)
        context.strokePath()
        context.addPath(Self.prompt)
        context.setStrokeColor(promptColor)
        context.strokePath()
        context.addPath(Self.cursor)
        context.setFillColor(promptColor)
        context.fillPath()
    }
}

/// Makes the dark, title-less window the app screens share.
@MainActor
package enum AppWindow {
    /// Centres the buttons of `window` in a title bar `barHeight` high, the first `inset` from the left edge.
    package static func positionTrafficLights(of window: NSWindow?, barHeight: CGFloat, inset: CGFloat) {
        guard let window, !window.styleMask.contains(.fullScreen),
            let close = window.standardWindowButton(.closeButton),
            let container = close.superview?.superview
        else { return }
        if container.frame.height != barHeight {
            container.frame = NSRect(
                x: container.frame.minX,
                y: window.frame.height - barHeight,
                width: container.frame.width,
                height: barHeight
            )
        }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, kind) in kinds.enumerated() {
            guard let button = window.standardWindowButton(kind), let parent = button.superview else { continue }
            let size = button.frame.size
            let centerY = parent.convert(NSPoint(x: 0, y: container.frame.height / 2), from: container).y
            let x =
                inset - (size.width - AppChromeMetrics.trafficLight) / 2
                + CGFloat(index) * Metrics.trafficLightSpacing
            button.setFrameOrigin(NSPoint(x: x, y: (centerY - size.height / 2).rounded()))
        }
    }

    /// A window of `size` whose content draws its own title bar.
    package static func make(size: NSSize, minSize: NSSize, title: String) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.Color.surfaceChrome.nsColor
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = minSize
        window.center()
        return window
    }
}
