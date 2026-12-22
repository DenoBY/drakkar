import AppKit
import DrakkarCore

/// A view of the sidebar with its planned height and the space above it.
struct Slot {
    let view: NSView
    let height: CGFloat
    let margin: CGFloat

    init(_ view: NSView, _ height: CGFloat, _ margin: CGFloat) {
        self.view = view
        self.height = height
        self.margin = margin
    }
}

/// An uppercase group label: `YOUR BRANCH`, `WORKSPACES`.
package final class SectionLabel: FlippedView {
    private let label = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)

    var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            label.stringValue = text
            needsLayout = true
        }
    }

    /// The width the label's field needs for the text on one line.
    var textWidth: CGFloat { label.fittingWidth }

    init() {
        super.init(frame: .zero)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        let padding = WorkspacesSidebarMetrics.labelPadding
        place(label, x: padding, height: bounds.height, width: bounds.width - padding * 2)
    }
}

/// "Not a git repository…" and the Initialize git button.
final class NoGitBlock: Surface {
    var onInitialize: (() -> Void)?
    private let text = TextLabel(
        "Not a git repository. Workspaces, review and the Git log need git.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    .wraps()
    private let button = ChromeButton("Initialize git", style: .secondary)

    init() {
        super.init()
        dividers = [.top]
        button.textColor = Theme.Color.textPrimary
        button.onPress = { [weak self] in self?.onInitialize?() }
        addSubview(text)
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = WorkspacesSidebarMetrics
        let width = bounds.width - Dims.labelPadding * 2
        let height = text.fittingHeight(width: width)
        text.frame = NSRect(x: Dims.labelPadding, y: Dims.noGitPadding, width: width, height: height)
        button.frame = NSRect(
            x: Dims.labelPadding,
            y: Dims.noGitPadding + height + Dims.noGitGap,
            width: button.intrinsicContentSize.width,
            height: Dims.buttonHeight
        )
    }
}
