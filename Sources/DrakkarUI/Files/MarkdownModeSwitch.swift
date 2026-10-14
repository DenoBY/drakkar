import AppKit
import DrakkarCore
import DrakkarState

/// Editor | Split | Preview: three icon segments floating at the top right of a Markdown file's
/// editor; ⌥⌘P cycles them.
final class MarkdownModeSwitch: Surface {
    var mode: MarkdownViewMode = .editor {
        didSet { segments.forEach { $0.isSelected = $0.mode == mode } }
    }
    /// Runs when the user picks another mode.
    var onPick: ((MarkdownViewMode) -> Void)?
    private var segments: [ModeSegment] = []

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.md
        )
        for mode in MarkdownViewMode.allCases {
            let segment = ModeSegment(mode: mode)
            segment.onPress = { [weak self] in
                guard let self, self.mode != mode else { return }
                self.onPick?(mode)
            }
            segments.append(segment)
            addSubview(segment)
        }
        mode = .editor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        typealias Dims = FilesMetrics
        let count = CGFloat(segments.count)
        let edge = Dims.markdownSwitchInset + borderWidth
        return NSSize(
            width: count * Dims.markdownSegmentWidth + (count - 1) * Dims.markdownSwitchInset + edge * 2,
            height: Dims.markdownSegmentHeight + edge * 2
        )
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let edge = Dims.markdownSwitchInset + borderWidth
        var x = edge
        for segment in segments {
            segment.frame = NSRect(x: x, y: edge, width: Dims.markdownSegmentWidth, height: Dims.markdownSegmentHeight)
            x += Dims.markdownSegmentWidth + Dims.markdownSwitchInset
        }
    }

    /// One segment: the mode's icon, raised when chosen, lit under the mouse.
    private final class ModeSegment: Surface {
        let mode: MarkdownViewMode
        var onPress: (() -> Void)?
        var isSelected = false {
            didSet { restyle() }
        }
        private let icon: IconView
        private var isHovered = false

        init(mode: MarkdownViewMode) {
            self.mode = mode
            let symbol: Icon =
                switch mode {
                case .editor: .markdownEditor
                case .split: .splitRight
                case .preview: .preview
                }
            icon = IconView(symbol, size: FilesMetrics.markdownSegmentIcon)
            super.init(cornerRadius: DesignTokens.Radius.sm)
            showsPointingHand = true
            addSubview(icon)
            let hint =
                switch mode {
                case .editor: "Editor only"
                case .split: "Editor and preview"
                case .preview: "Preview only"
                }
            toolTip = hint + " · ⌥⌘P cycles"
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(mode.rawValue.capitalized)
            restyle()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func layout() {
            super.layout()
            let size = FilesMetrics.markdownSegmentIcon
            icon.frame = NSRect(
                x: ((bounds.width - size) / 2).rounded(),
                y: ((bounds.height - size) / 2).rounded(),
                width: size,
                height: size
            )
        }

        // The segments float over the editor's text view, whose I-beam rect overlaps theirs and
        // leaves the winner undefined; a cursor update goes to the view on top.
        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                    owner: self
                )
            )
            super.updateTrackingAreas()
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.pointingHand.set()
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
            onPress?()
        }

        private func restyle() {
            if isSelected {
                background = Theme.Color.surfacePressed
            } else {
                background = isHovered ? Theme.Color.surfaceSelected : nil
            }
            icon.color = isSelected || isHovered ? Theme.Color.textPrimary : Theme.Color.textMuted
            setAccessibilityValue(isSelected)
        }
    }
}
