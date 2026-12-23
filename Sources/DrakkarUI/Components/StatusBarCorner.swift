import AppKit
import DrakkarCore
import DrakkarState

/// The right end of a project window's status bar, the same in every mode: the background activities while some run,
/// then the switch that keeps the screen on.
///
/// It never gives way: a bar lays its own items out left of what ``place(in:)`` returns.
final class StatusBarCorner {
    private let tasks: ActivityCorner
    private let awake: AwakeButton

    init(app: any ProjectWindowApp) {
        tasks = ActivityCorner(center: app.activitiesApp.activities)
        awake = AwakeButton(screen: app.screenAwake)
    }

    func add(to bar: NSView) {
        bar.addSubview(tasks)
        bar.addSubview(awake)
    }

    /// - Returns: Where the text of the bar's own items ends.
    func place(in bar: NSView) -> CGFloat {
        let height = bar.bounds.height
        let awakeStart = awake.place(atRight: bar.bounds.width - Metrics.statusBarPadding, height: height)
        let end = awakeStart - AwakeButton.gap
        let tasksStart = tasks.place(atRight: end, height: height)
        return tasksStart < end ? tasksStart - Metrics.statusBarGap : end
    }
}

/// Keeps this Mac's screen on until it is pressed again: a cup, `accentText` while it does.
final class AwakeButton: PressControl {
    static let gap: CGFloat = DesignTokens.Space.s10
    static let identifier = "keepScreenOn"
    private static let iconSize: CGFloat = DesignTokens.Space.s14
    private let screen: ScreenAwake
    private let icon = IconView(.coffee, size: AwakeButton.iconSize)
    private var loop: ObservationLoop?

    init(screen: ScreenAwake) {
        self.screen = screen
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = ActivityCornerMetrics.radius
        addSubview(icon)
        setAccessibilityLabel("Keep the screen on")
        setAccessibilityIdentifier(Self.identifier)
        onPress = { [weak self] in self?.screen.toggle() }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    /// - Returns: Where the cup begins.
    func place(atRight right: CGFloat, height: CGFloat) -> CGFloat {
        let inset = ActivityCornerMetrics.inset
        let side = ActivityCornerMetrics.height
        let start = right - Self.iconSize
        frame = NSRect(
            x: start - inset,
            y: ((height - side) / 2).rounded(),
            width: Self.iconSize + inset * 2,
            height: side
        )
        icon.frame = NSRect(
            x: inset,
            y: (side - Self.iconSize) / 2,
            width: Self.iconSize,
            height: Self.iconSize
        )
        return start
    }

    private func render() {
        let isOn = screen.isOn
        toolTip = isOn ? "The screen stays on until you click again" : "Keep the screen on and this Mac awake"
        setAccessibilityValue(isOn)
        paint()
    }

    private func paint() {
        layer?.backgroundColor = hovering ? Theme.Color.surfaceSelected.nsColor.cgColor : nil
        icon.color =
            screen.isOn ? Theme.Color.accentText : hovering ? Theme.Color.textBody : Theme.Color.textMuted
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        paint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }
}
