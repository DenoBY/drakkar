import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the tree header buttons, from `TreeControls.dc.html`: 16-point icons on 24-point squares, 2 apart.
enum TreeControlsMetrics {
    static let button: CGFloat = 24
    static let icon: CGFloat = 16
    static let gap: CGFloat = 2
}

/// The buttons at the right end of a tree's header: Select opened file (Files only), Expand all, Collapse all.
///
/// A button with nothing to do is dim. No tooltips: the icons are the standard ones.
final class TreeControls: FlippedView {
    var onLocate: (() -> Void)?
    var onExpandAll: (() -> Void)?
    var onCollapseAll: (() -> Void)?
    private let locate: ChromeButton?
    private let expand = ChromeButton(icon: .expandAll, style: .statusIcon)
    private let collapse = ChromeButton(icon: .collapseAll, style: .statusIcon)

    /// Creates the buttons; `locates` adds Select opened file in front.
    init(locates: Bool) {
        locate = locates ? ChromeButton(icon: .locate, style: .statusIcon) : nil
        super.init(frame: .zero)
        locate?.onPress = { [weak self] in self?.onLocate?() }
        expand.onPress = { [weak self] in self?.onExpandAll?() }
        collapse.onPress = { [weak self] in self?.onCollapseAll?() }
        locate?.setAccessibilityLabel("Select opened file")
        expand.setAccessibilityLabel("Expand all")
        collapse.setAccessibilityLabel("Collapse all")
        for button in buttons {
            button.iconSize = TreeControlsMetrics.icon
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var buttons: [ChromeButton] {
        [locate, expand, collapse].compactMap(\.self)
    }

    /// The width the buttons take.
    var width: CGFloat {
        let count = CGFloat(buttons.count)
        return count * TreeControlsMetrics.button + (count - 1) * TreeControlsMetrics.gap
    }

    /// Dims the buttons with nothing to do.
    func update(_ folds: TreeFolds, canLocate: Bool = false) {
        if locate?.isEnabled != canLocate { locate?.isEnabled = canLocate }
        if expand.isEnabled != folds.canExpand { expand.isEnabled = folds.canExpand }
        if collapse.isEnabled != folds.canCollapse { collapse.isEnabled = folds.canCollapse }
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        let size = TreeControlsMetrics.button
        for button in buttons {
            button.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
            x += size + TreeControlsMetrics.gap
        }
    }
}
