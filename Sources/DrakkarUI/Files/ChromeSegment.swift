import AppKit
import DrakkarCore

/// One segment of a group floating over a file (Markdown's modes, the picture zoom): an icon or a
/// word; lit, lit under the mouse, or grey when it cannot act.
///
/// Its accessibility role is `.radioButton` in a pick of one, `.button` for an action; either way
/// its value is whether it is lit.
final class ChromeSegment: Surface {
    var onPress: (() -> Void)?
    var isLit = false {
        didSet { if isLit != oldValue { restyle() } }
    }
    var isEnabled = true {
        didSet {
            if isEnabled != oldValue {
                showsPointingHand = isEnabled
                restyle()
            }
        }
    }
    private let icon: IconView?
    private let label: TextLabel?
    private var isHovered = false

    init(icon symbol: Icon, role: NSAccessibility.Role = .button) {
        icon = IconView(symbol, size: FilesMetrics.markdownSegmentIcon)
        label = nil
        super.init(cornerRadius: DesignTokens.Radius.sm)
        setUp(role: role)
    }

    init(title: String) {
        icon = nil
        label = TextLabel(
            title,
            font: DesignTokens.Text.body.resized(to: Scale.font(FilesMetrics.zoomTextFont)),
            color: Theme.Color.textMuted
        )
        label?.alignment = .center
        super.init(cornerRadius: DesignTokens.Radius.sm)
        setUp(role: .button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUp(role: NSAccessibility.Role) {
        showsPointingHand = true
        setAccessibilityElement(true)
        setAccessibilityRole(role)
        if let icon { addSubview(icon) }
        if let label { addSubview(label) }
        restyle()
    }

    /// The width a word needs with its padding; an icon segment's own is fixed.
    var fittingWidth: CGFloat {
        guard let label else { return FilesMetrics.markdownSegmentWidth }
        return ceil(label.fittingWidth) + FilesMetrics.zoomTextPadding * 2
    }

    override func layout() {
        super.layout()
        if let icon {
            let size = FilesMetrics.markdownSegmentIcon
            icon.frame = NSRect(
                x: ((bounds.width - size) / 2).rounded(),
                y: ((bounds.height - size) / 2).rounded(),
                width: size,
                height: size
            )
        }
        if let label { place(label, x: 0, height: bounds.height, width: bounds.width) }
    }

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        restyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        restyle()
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { onPress?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }

    private func restyle() {
        let color: RGBA
        if !isEnabled {
            background = nil
            color = Theme.Color.textDisabled
        } else if isLit {
            background = Theme.Color.surfacePressed
            color = Theme.Color.textPrimary
        } else {
            background = isHovered ? Theme.Color.surfaceSelected : nil
            color = isHovered ? Theme.Color.textPrimary : Theme.Color.textMuted
        }
        icon?.color = color
        label?.color = color
        setAccessibilityEnabled(isEnabled)
        setAccessibilityValue(isLit)
    }
}
