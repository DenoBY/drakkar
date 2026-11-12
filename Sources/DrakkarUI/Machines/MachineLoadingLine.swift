import AppKit
import DrakkarCore

/// A spinner and `Loading sessions from dev-1…` over a list whose things of a server are still on their way.
final class MachineLoadingLine: FlippedView {
    private let spinner = SpinnerView(
        diameter: MachineMetrics.spinner,
        line: MachineMetrics.spinnerLine,
        arc: Theme.Color.statusWorking
    )
    private let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        [spinner, label].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The words of the line, hidden for `nil`.
    var text: String? {
        get { isHidden ? nil : label.stringValue }
        set {
            label.stringValue = newValue ?? ""
            isHidden = newValue == nil
            spinner.isSpinning = newValue != nil
            needsLayout = true
        }
    }

    /// The height of one line of its words.
    static var height: CGFloat { CGFloat(DesignTokens.Text.small.lineHeight) }

    override func layout() {
        super.layout()
        let side = MachineMetrics.spinner
        spinner.frame = NSRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        let x = side + MachineMetrics.loadingGap
        place(label, x: x, height: bounds.height, width: max(0, bounds.width - x))
    }
}
