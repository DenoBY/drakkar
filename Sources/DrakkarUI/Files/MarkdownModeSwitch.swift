import AppKit
import DrakkarCore
import DrakkarState

/// Editor | Split | Preview: three icon segments floating at the top right of the editor of a file with a preview;
/// Markdown preview's shortcut cycles them.
package final class MarkdownModeSwitch: SegmentedControl {
    var mode: MarkdownViewMode {
        get { MarkdownViewMode.allCases[selectedIndex] }
        set { choice = MarkdownViewMode.allCases.firstIndex(of: newValue) }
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

    package init() {
        let modes = MarkdownViewMode.allCases
        super.init(
            modes.map { Segment(icon: Self.icon(of: $0), named: $0.rawValue.capitalized) },
            selectedIndex: 0,
            size: .floating
        )
        choosesOnPress = false
        onChange = { [weak self] index in self?.onPick?(MarkdownViewMode.allCases[index]) }
        updateHints()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateHints() {
        for (index, mode) in MarkdownViewMode.allCases.enumerated() {
            let hint = Self.hint(of: mode, preview: previewName)
            setHint(cycleKeys.map { "\(hint) · cycle (\($0))" } ?? hint, at: index)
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
