import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the `⇄ frontend` chip, from the linked rows of `Main.dc.html` ("Proposal — worktrees", block 4).
enum LinkChipMetrics {
    /// `height: 18px; padding: 0 5px; gap: 4px`.
    static let height: CGFloat = 18
    static let padding: CGFloat = 5
    static let gap: CGFloat = 4
    /// The chip sits 6 points after the name.
    static let nameGap: CGFloat = 6
}

/// Names and lookups the views of a linked workspace share: the sidebar rows, Review and Delete.
@MainActor
enum LinkNames {
    /// The project the chip names: the first other member's repository.
    static func otherProject(of link: WorkspaceLink, besides workspace: WorkspaceModel) -> String? {
        link.others(than: workspace.path).first.map { repository($0.projectRoot) }
    }

    /// The repository's folder name, such as `frontend`.
    static func repository(_ root: URL) -> String {
        root.standardizedFileURL.lastPathComponent
    }

    /// `claude · working` of the primary member's row as `claude in backend · working`.
    static func secondaryNote(_ note: String, primary: String) -> String {
        for agent in ["claude", "shell"] where note == agent || note.hasPrefix(agent + " ·") {
            return "\(agent) in \(primary)" + note.dropFirst(agent.count)
        }
        return "\(primary) · \(note)"
    }

    /// A folder's path for comparing: git prints `/private/var/…` where Foundation says `/var/…`, and
    /// worktree paths end in `/`.
    static func pathKey(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The workspace of `store` at `worktree`, as a member of a link names it.
    static func workspace(at worktree: URL, in store: ProjectStore) -> WorkspaceModel? {
        let key = pathKey(worktree)
        return store.workspaces.first { pathKey($0.path) == key }
    }

    /// Opens the project at `root` (from its window, or opening it) and hands it over.
    static func withProject(at root: URL, app: AppStore, _ body: @escaping (ProjectStore) -> Void) {
        if let store = app.project(at: root) {
            body(store)
            return
        }
        Task { [weak app] in
            guard let app else { return }
            body(await app.open(root))
        }
    }
}

/// The chip of a linked workspace: `⇄ frontend`, the other project it also lives in.
///
/// A click opens that project at the same workspace; the row under the chip does not get it.
final class LinkChip: Surface {
    var onPress: (() -> Void)?
    private let arrows = TextLabel("⇄", style: DesignTokens.Text.caption, color: Theme.Color.statusRemote)
    private let name = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textBody)

    init() {
        super.init(background: Theme.Color.surfacePressed, cornerRadius: DesignTokens.Radius.xs)
        addSubview(arrows)
        addSubview(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the other project's name; `pressable` adds the hand and the hint.
    func show(project: String, pressable: Bool = true) {
        name.stringValue = project
        showsPointingHand = pressable
        toolTip = pressable ? "Open \(project) at this workspace" : nil
        needsLayout = true
    }

    var fittingWidth: CGFloat {
        LinkChipMetrics.padding * 2 + arrows.fittingWidth + LinkChipMetrics.gap + name.fittingWidth
    }

    override var fittingSize: NSSize {
        NSSize(width: fittingWidth, height: LinkChipMetrics.height)
    }

    override func layout() {
        super.layout()
        typealias Dims = LinkChipMetrics
        let arrowsWidth = arrows.fittingWidth
        place(arrows, x: Dims.padding, height: bounds.height, width: arrowsWidth)
        let nameX = Dims.padding + arrowsWidth + Dims.gap
        place(name, x: nameX, height: bounds.height, width: max(0, bounds.width - nameX - Dims.padding))
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard onPress != nil else {
            super.mouseUp(with: event)
            return
        }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
}
