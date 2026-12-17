import AppKit
import DrakkarCore
import DrakkarState

/// The machine's name in a mono frame after a name in mixed lists: the branch name's colour in a solid
/// control-border frame; offline faint and dashed; the name yellow or red when something is wrong there.
package final class MachineLabelView: NSView {
    package var name: String {
        didSet { invalidate() }
    }
    package var tone: MachineTone {
        didSet { invalidate() }
    }

    package init(name: String, tone: MachineTone) {
        self.name = name
        self.tone = tone
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    private var text: NSAttributedString {
        NSAttributedString(
            string: name,
            attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: tone.color.nsColor]
        )
    }

    /// The width it takes: the name and its insets.
    package var fittingWidth: CGFloat {
        (text.size().width + MachineMetrics.labelInset * 2).rounded(.up)
    }

    /// The height it takes: a line of mono small.
    package static var height: CGFloat { DesignTokens.Text.monoSmall.lineHeight + 2 }

    private func invalidate() {
        setAccessibilityLabel(name)
        needsDisplay = true
    }

    override package func draw(_ dirtyRect: NSRect) {
        let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outline = NSBezierPath(
            roundedRect: frame,
            xRadius: MachineMetrics.labelRadius,
            yRadius: MachineMetrics.labelRadius
        )
        outline.lineWidth = Metrics.borderWidth
        if tone == .offline { outline.setLineDash(MachineMetrics.labelDash, count: 2, phase: 0) }
        tone.frameColor.nsColor.setStroke()
        outline.stroke()
        let text = text
        let size = text.size()
        text.draw(at: NSPoint(x: MachineMetrics.labelInset, y: ((bounds.height - size.height) / 2).rounded()))
    }
}
