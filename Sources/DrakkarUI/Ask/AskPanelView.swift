import AppKit
import DrakkarState

/// The Ask panel in the slot right of the work area, left of the right rail: a header on the tab strip's line and
/// Review header's, the conversation under it, its divider on the left.
package final class AskPanelView: Surface {
    private let project: ProjectStore
    /// The row on top, as tall as the tab strip and Review's header: its bottom divider runs on with theirs.
    let header = Surface(background: Theme.Color.surfaceSidebar)
    /// Everything under the header.
    let body = FlippedView()

    /// Creates the panel of `project`, about the copy its shown place's conversations name.
    package init(project: ProjectStore) {
        self.project = project
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.left]
        header.dividers = [.bottom]
        addSubview(header)
        addSubview(body)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        let headerHeight = Metrics.tabStripHeight
        let width = max(0, bounds.width - 1)
        header.frame = NSRect(x: 1, y: 0, width: width, height: headerHeight)
        body.frame = NSRect(x: 1, y: headerHeight, width: width, height: max(0, bounds.height - headerHeight))
    }
}
