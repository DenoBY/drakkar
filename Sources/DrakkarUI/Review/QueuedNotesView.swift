import AppKit
import DrakkarCore
import DrakkarState

/// Review's notes waiting for the place's server, where Send stands: a spinner, `Waiting for dev-1 to send 2 notes`
/// and Cancel.
final class QueuedNotesView: FlippedView {
    var onCancel: (() -> Void)?
    private let spinner = SpinnerView(
        diameter: ReviewMetrics.queuedSpinner,
        line: ReviewMetrics.queuedSpinnerLine,
        arc: Theme.Color.statusWorking
    )
    private let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let cancel = ChromeButton("Cancel", style: .link)

    override init(frame: NSRect) {
        super.init(frame: frame)
        cancel.onPress = { [weak self] in self?.onCancel?() }
        [spinner, label, cancel].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows how many notes wait for `machine`, and spins while shown.
    func show(notes: Int, machine: String) {
        label.stringValue = "Waiting for \(machine) to send " + ReviewNaming.plural(notes, "note", "notes")
        spinner.isSpinning = true
        needsLayout = true
    }

    override var isHidden: Bool {
        didSet { if isHidden { spinner.isSpinning = false } }
    }

    /// Its width: the spinner, the line and Cancel with their gaps.
    var fittingWidth: CGFloat {
        let gap = ReviewMetrics.queuedGap
        return ReviewMetrics.queuedSpinner + gap + label.fittingWidth + gap + cancel.intrinsicContentSize.width
    }

    override func layout() {
        super.layout()
        let gap = ReviewMetrics.queuedGap
        let height = bounds.height
        let size = ReviewMetrics.queuedSpinner
        spinner.frame = NSRect(x: 0, y: (height - size) / 2, width: size, height: size)
        var x = size + gap
        let width = label.fittingWidth
        label.frame = NSRect(
            x: x,
            y: (height - label.fittingSize.height) / 2,
            width: width,
            height: label.fittingSize.height
        )
        x += width + gap
        let link = cancel.intrinsicContentSize
        cancel.frame = NSRect(x: x, y: (height - link.height) / 2, width: link.width, height: link.height)
    }
}
