import AppKit
import DrakkarCore
import DrakkarState

/// Editor | Split | Preview: three icon segments floating at the top right of the editor of a file with a preview;
/// Markdown preview's shortcut cycles them.
final class MarkdownModeSwitch: Surface {
    var mode: MarkdownViewMode = .editor {
        didSet { for (each, segment) in zip(MarkdownViewMode.allCases, segments) { segment.isLit = each == mode } }
    }
    /// The shortcut that cycles the modes, which the segments' tooltips name; `nil` for none.
    var cycleKeys: String? {
        didSet {
            guard cycleKeys != oldValue else { return }
            updateHints()
        }
    }
    /// What Preview shows, as the tooltips name it: `preview`, or `table` for a CSV file.
    var previewName = "preview" {
        didSet {
            guard previewName != oldValue else { return }
            updateHints()
        }
    }
    /// Runs when the user picks another mode.
    var onPick: ((MarkdownViewMode) -> Void)?
    /// One per mode, in `MarkdownViewMode.allCases` order.
    private var segments: [ChromeSegment] = []

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.md
        )
        for mode in MarkdownViewMode.allCases {
            let segment = ChromeSegment(icon: Self.icon(of: mode), role: .radioButton)
            segment.setAccessibilityLabel(mode.rawValue.capitalized)
            segment.onPress = { [weak self] in
                guard let self, self.mode != mode else { return }
                self.onPick?(mode)
            }
            segments.append(segment)
            addSubview(segment)
        }
        mode = .editor
        updateHints()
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

    private func updateHints() {
        for (mode, segment) in zip(MarkdownViewMode.allCases, segments) {
            let hint = Self.hint(of: mode, preview: previewName)
            segment.toolTip = cycleKeys.map { "\(hint) · cycle (\($0))" } ?? hint
        }
    }

    /// The segment's icon.
    private static func icon(of mode: MarkdownViewMode) -> Icon {
        switch mode {
        case .editor: .markdownEditor
        case .split: .splitRight
        case .preview: .preview
        }
    }

    /// What the segment's tooltip says it shows.
    private static func hint(of mode: MarkdownViewMode, preview: String) -> String {
        switch mode {
        case .editor: "Editor only"
        case .split: "Editor and \(preview)"
        case .preview: "\(preview.prefix(1).uppercased())\(preview.dropFirst()) only"
        }
    }
}
