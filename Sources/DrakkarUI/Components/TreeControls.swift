import AppKit
import DrakkarState

/// Sizes of the tree header buttons in the Files panel and Review: 16-point icons on 24-point squares, 2 apart.
enum TreeControlsMetrics {
    static let button: CGFloat = 24
    static let icon: CGFloat = 16
    static let gap: CGFloat = 2
}

/// The buttons at the right end of a tree's header: Select opened file (Files only), Expand all, Collapse all,
/// and the eye that shows or hides excluded folders such as `node_modules` (Files only).
///
/// A button with nothing to do is disabled, in `text-disabled`. No tooltips: the icons are the usual ones of a code editor's tree.
final class TreeControls: FlippedView {
    var onLocate: (() -> Void)?
    var onExpandAll: (() -> Void)?
    var onCollapseAll: (() -> Void)?
    var onToggleExcluded: (() -> Void)?
    private let locate: ChromeButton?
    private let expand = ChromeButton(icon: .expandAll, style: .statusIcon)
    private let collapse = ChromeButton(icon: .collapseAll, style: .statusIcon)
    private let eye: ChromeButton?

    /// Creates the buttons; `locates` adds Select opened file in front, `togglesExcluded` the eye at the end.
    init(locates: Bool, togglesExcluded: Bool = false) {
        locate = locates ? ChromeButton(icon: .locate, style: .statusIcon) : nil
        eye = togglesExcluded ? ChromeButton(icon: .eyeOff, style: .statusIcon) : nil
        super.init(frame: .zero)
        locate?.onPress = { [weak self] in self?.onLocate?() }
        expand.onPress = { [weak self] in self?.onExpandAll?() }
        collapse.onPress = { [weak self] in self?.onCollapseAll?() }
        eye?.onPress = { [weak self] in self?.onToggleExcluded?() }
        locate?.setAccessibilityLabel("Select opened file")
        expand.setAccessibilityLabel("Expand all")
        collapse.setAccessibilityLabel("Collapse all")
        eye?.setAccessibilityLabel("Show excluded folders")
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
        [locate, expand, collapse, eye].compactMap(\.self)
    }

    /// The width the buttons on screen take.
    var width: CGFloat {
        let count = CGFloat(buttons.filter { !$0.isHidden }.count)
        return max(0, count * TreeControlsMetrics.button + (count - 1) * TreeControlsMetrics.gap)
    }

    /// Shows only the buttons that fit in `available`, dropping first those a narrow panel misses least: Select
    /// opened file (the tree follows the file in front), then the eye, Expand all, Collapse all; returns their width.
    @discardableResult
    func fit(in available: CGFloat) -> CGFloat {
        let step = TreeControlsMetrics.button + TreeControlsMetrics.gap
        let fitting = max(0, Int(((available + TreeControlsMetrics.gap) / step).rounded(.down)))
        let dropOrder = [locate, eye, expand, collapse].compactMap(\.self)
        let dropped = Set(dropOrder.prefix(max(0, buttons.count - fitting)).map(ObjectIdentifier.init))
        for button in buttons {
            let hidden = dropped.contains(ObjectIdentifier(button))
            if button.isHidden != hidden { button.isHidden = hidden }
        }
        needsLayout = true
        return width
    }

    /// Disables the buttons with nothing to do; the eye is crossed out while excluded folders are hidden (default)
    /// and pressed while they are shown.
    func update(_ folds: TreeFolds, canLocate: Bool = false, hidesExcluded: Bool = false) {
        if locate?.isEnabled != canLocate { locate?.isEnabled = canLocate }
        if expand.isEnabled != folds.canExpand { expand.isEnabled = folds.canExpand }
        if collapse.isEnabled != folds.canCollapse { collapse.isEnabled = folds.canCollapse }
        guard let eye, eye.isOn == hidesExcluded else { return }
        eye.isOn = !hidesExcluded
        eye.icon = hidesExcluded ? .eyeOff : .eye
        // What a press does, as the icon has no words.
        eye.setAccessibilityLabel(hidesExcluded ? "Show excluded folders" : "Hide excluded folders")
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        let size = TreeControlsMetrics.button
        for button in buttons where !button.isHidden {
            button.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
            x += size + TreeControlsMetrics.gap
        }
    }
}
