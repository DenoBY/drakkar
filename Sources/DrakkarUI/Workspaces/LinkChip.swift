import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the `⇄ frontend` chip, from the linked rows of `Main.dc.html` (block 4 of
/// "Worktree: копии агентов, пропавшие папки, External, связанные воркспейсы").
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

    /// `working` of the primary member's claude as `claude in backend · working`, `shell` as
    /// `shell in backend`; other lines as `backend · 2 tabs`.
    static func secondaryNote(_ note: WorkspaceNote, primary: String) -> String {
        if let agent = note.agent { return "\(agent.name) in \(primary) · \(note.text)" }
        let shell = AgentKind.shell.name
        if note.text == shell || note.text.hasPrefix(shell + " ·") {
            return "\(shell) in \(primary)" + note.text.dropFirst(shell.count)
        }
        return "\(primary) · \(note.text)"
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

/// What the `⇄` chip of a sidebar row shows (`Main.dc.html`, "Агенты создают воркспейсы", block 3).
struct LinkChipContent: Equatable {
    /// The other project, such as `frontend`; `nil` under a linked parent, whose chip names it already.
    var project: String?
    /// The other project's name for the hint, also when the chip leaves it out.
    var otherProject: String
    /// Lines the other half changed; `nil` when its project is not open.
    var additions: Int?
    var deletions: Int?

    /// True when the other half's project is not open, so its changes are not known.
    var isUnknown: Bool {
        additions == nil && deletions == nil
    }

    /// True when the other half is known to have no changes yet: the chip is outlined and dimmed.
    var isEmpty: Bool {
        !isUnknown && (additions ?? 0) == 0 && (deletions ?? 0) == 0
    }

    /// True when the chip shows the other half's counts.
    var showsCounts: Bool {
        !isUnknown && !isEmpty
    }

    /// `frontend: +54 −2 · Open in frontend`; `frontend: not open · Open in frontend` while Drakkar
    /// does not know.
    var hint: String {
        let counts: String
        if isUnknown {
            counts = "not open"
        } else if isEmpty {
            counts = "no changes"
        } else {
            let added = (additions ?? 0) > 0 ? "+\(additions ?? 0)" : ""
            let removed = (deletions ?? 0) > 0 ? "−\(deletions ?? 0)" : ""
            counts = [added, removed].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return "\(otherProject): \(counts) · Open in \(otherProject)"
    }
}

/// The chip of a linked workspace: `⇄ frontend`, the other project it also lives in; in the sidebar
/// with the other half's changes, `⇄ frontend +48 −6`, outlined and dimmed while it has none.
///
/// A click opens that project at the same workspace; the row under the chip does not get it.
final class LinkChip: Surface {
    var onPress: (() -> Void)?
    private let arrows = TextLabel("⇄", style: DesignTokens.Text.caption, color: Theme.Color.statusRemote)
    private let name = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textBody)
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)

    init() {
        super.init(background: Theme.Color.surfacePressed, cornerRadius: DesignTokens.Radius.xs)
        counts.isHidden = true
        addSubview(arrows)
        addSubview(name)
        addSubview(counts)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the other project's name; `pressable` adds the hand and the hint.
    func show(project: String, pressable: Bool = true) {
        name.stringValue = project
        name.isHidden = false
        counts.isHidden = true
        filled(true)
        showsPointingHand = pressable
        toolTip = pressable ? "Open \(project) at this workspace" : nil
        needsLayout = true
    }

    /// Shows a sidebar row's chip: the project when given, then the other half's changes.
    func show(_ content: LinkChipContent) {
        name.stringValue = content.project ?? ""
        name.isHidden = content.project == nil
        counts.isHidden = !content.showsCounts
        if content.showsCounts {
            let font = DesignTokens.Text.monoSmall.nsFont
            let text = RichText.counts(content.additions ?? 0, content.deletions ?? 0, font: font)
            counts.attributedStringValue = text.value
        }
        filled(!content.isEmpty)
        showsPointingHand = true
        toolTip = content.hint
        needsLayout = true
    }

    /// Filled with the arrows in the remote colour, or outlined with everything faint.
    private func filled(_ isFilled: Bool) {
        background = isFilled ? Theme.Color.surfacePressed : nil
        border = isFilled ? nil : Theme.Color.borderControl
        arrows.color = isFilled ? Theme.Color.statusRemote : Theme.Color.textFaint
        name.color = isFilled ? Theme.Color.textBody : Theme.Color.textFaint
    }

    var fittingWidth: CGFloat {
        let parts = [name, counts].filter { !$0.isHidden }.map { LinkChipMetrics.gap + $0.fittingWidth }
        return LinkChipMetrics.padding * 2 + arrows.fittingWidth + parts.reduce(0, +)
    }

    override var fittingSize: NSSize {
        NSSize(width: fittingWidth, height: LinkChipMetrics.height)
    }

    override func layout() {
        super.layout()
        typealias Dims = LinkChipMetrics
        let arrowsWidth = arrows.fittingWidth
        place(arrows, x: Dims.padding, height: bounds.height, width: arrowsWidth)
        var x = Dims.padding + arrowsWidth
        for label in [name, counts] where !label.isHidden {
            x += Dims.gap
            let width = min(label.fittingWidth, max(0, bounds.width - x - Dims.padding))
            place(label, x: x, height: bounds.height, width: width)
            x += width
        }
    }

    // Without its own action the chip is part of the row, which needs the press as well as the release.
    override func mouseDown(with event: NSEvent) {
        if onPress == nil { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard onPress != nil else {
            super.mouseUp(with: event)
            return
        }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
}
