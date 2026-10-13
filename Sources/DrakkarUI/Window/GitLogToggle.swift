import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Git log toggle, from variant C of `ToolStrip.dc.html`: a 22-point square with a
/// 13-point icon, `margin-left: -8px` into the bar's padding, `gap: 12px` before the bar's text.
private enum GitLogToggleMetrics {
    static let side: CGFloat = 22
    static let icon: CGFloat = 13
    static let pull: CGFloat = 8
    static let gap: CGFloat = 12
}

/// The Git log button (⌘9) at the left end of the status bar, the same in every mode.
///
/// Lit while the log is open; hidden in a folder without git, which has no log.
package final class GitLogToggle: ChromeButton {
    private weak var project: ProjectStore?
    private var loop: ObservationLoop?

    init(project: ProjectStore) {
        self.project = project
        super.init(icon: .commit, style: .statusIcon)
        iconSize = GitLogToggleMetrics.icon
        toolTip = "Show or hide the Git log (⌘9)"
        onPress = { [weak project] in project?.toggleGitLog() }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let hidden = !project.repository.isGit
        if isHidden != hidden {
            isHidden = hidden
            // The bar's text moves to the left edge, or back after the toggle.
            superview?.needsLayout = true
        }
        isOn = project.isGitLogOpen
    }

    /// Places the toggle at the left end of its bar.
    ///
    /// - Parameter padding: The bar's left padding, where its text starts without the toggle.
    /// - Returns: Where the bar's text starts.
    func layoutLeading(padding: CGFloat) -> CGFloat {
        guard !isHidden, let bar = superview else { return padding }
        typealias Dims = GitLogToggleMetrics
        frame = NSRect(
            x: padding - Dims.pull,
            y: ((bar.bounds.height - Dims.side) / 2).rounded(),
            width: Dims.side,
            height: Dims.side
        )
        return frame.maxX + Dims.gap
    }
}
