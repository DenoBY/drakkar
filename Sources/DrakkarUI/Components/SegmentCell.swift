import AppKit
import DrakkarCore

/// The track segments stand in. ``SegmentedControl`` lays plain choices in it; a control with segments of its own
/// (Review's compare switch, the picture zoom) lays ``SegmentCell``s by the size's `edge`, `gap` and `segmentHeight`.
package class SegmentTrack: Surface {
    let size: SegmentedControl.Size

    init(size: SegmentedControl.Size) {
        self.size = size
        super.init(background: size.track, border: size.border, cornerRadius: size.radius)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func segmentFrame(x: CGFloat, width: CGFloat) -> NSRect {
        NSRect(x: x, y: size.edge, width: width, height: size.segmentHeight)
    }
}

/// One segment of a ``SegmentTrack``: raised while chosen, lit under the pointer in a size that lights, grey when it
/// cannot act; the pointing hand, the click and what VoiceOver hears; what stands in it is the subclass's.
package class SegmentCell: Surface {
    var onPress: (() -> Void)?
    var isSelected = false {
        didSet { restyle() }
    }
    var isEnabled = true {
        didSet {
            showsPointingHand = isEnabled
            restyle()
        }
    }
    let size: SegmentedControl.Size
    private let role: NSAccessibility.Role?
    private let chosenFill: RGBA
    private var isHovered = false

    /// A `nil` role keeps the segment out of accessibility; one lit only while its menu is open takes the hover's
    /// fill as `chosenFill`.
    init(size: SegmentedControl.Size, role: NSAccessibility.Role?, chosenFill: RGBA = Theme.Color.surfacePressed) {
        self.size = size
        self.role = role
        self.chosenFill = chosenFill
        super.init(cornerRadius: size.segmentRadius)
        showsPointingHand = true
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func tint(_ color: RGBA) {}

    /// A subclass calls it once its content is made.
    final func restyle() {
        let lights = isEnabled && isHovered
        if isSelected {
            background = chosenFill
        } else {
            background = lights ? size.hoverFill : nil
        }
        guard isEnabled else { return tint(Theme.Color.textDisabled) }
        tint(isSelected || lights ? Theme.Color.textPrimary : size.unchosenText)
    }

    override package func updateTrackingAreas() {
        if size.hoverFill != nil { resetTrackingArea() }
        super.updateTrackingAreas()
    }

    override package func mouseEntered(with event: NSEvent) {
        guard size.hoverFill != nil else { return super.mouseEntered(with: event) }
        isHovered = true
        restyle()
    }

    override package func mouseExited(with event: NSEvent) {
        guard size.hoverFill != nil else { return super.mouseExited(with: event) }
        isHovered = false
        restyle()
    }

    override package func mouseDown(with event: NSEvent) {
        if isEnabled { onPress?() }
    }

    override package func isAccessibilityElement() -> Bool { role != nil }

    override package func accessibilityRole() -> NSAccessibility.Role? { role ?? super.accessibilityRole() }

    override package func accessibilityValue() -> Any? { role == nil ? super.accessibilityValue() : isSelected }

    override package func isAccessibilityEnabled() -> Bool { isEnabled }

    override package func accessibilityPerformPress() -> Bool {
        guard role != nil, isEnabled, let onPress else { return false }
        onPress()
        return true
    }
}
