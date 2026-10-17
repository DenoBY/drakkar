import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Also in row, from `NewWorkspace.dc.html` (blocks 1 and 2 of
/// "New workspace: тип и имя ветки, папка вне проекта, Also in").
enum AlsoInMetrics {
    /// The project select: `width: 182px`.
    static let projectWidth: CGFloat = 182
    static let hintWidth: CGFloat = 200
    static let projectMenuWidth: CGFloat = 260
    /// The select while linked workspaces cannot be made, faded like a disabled button.
    static let disabledAlpha: CGFloat = 0.5
}

/// The Also in row of the New workspace form: another open project gets the same workspace, from its
/// own Based on. v1 offers one project.
///
/// It is off, with a note, while linked workspaces cannot be made: the workspace Location is inside
/// the repository.
final class AlsoInRow: FlippedView {
    /// The project or its base changed.
    var onChange: (() -> Void)?
    /// The chosen project, `nil` for none.
    private(set) var other: ProjectStore?
    /// The branch the other project's worktree starts from.
    private(set) var base: String?

    private weak var project: ProjectStore?
    private let isAvailable: Bool
    private var refs: [BranchRef] = []
    private var refsTask: Task<Void, Never>?

    private let label = TextLabel("Also in", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let hint = TextLabel("another open project", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let baseLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let projectButton = FormSelect(icon: .folder)
    private let baseButton = FormSelect(icon: .branch, iconColor: Theme.Color.statusRemote)
    private let note = TextLabel(
        "Linked workspaces live in the workspace Location, which is inside the repository now: "
            + "pick one outside it in Settings › Workspaces & Git.",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    .wraps()

    init(project: ProjectStore) {
        self.project = project
        isAvailable = project.newLinkFolders(named: "", alsoIn: []) != nil
        super.init(frame: .zero)
        hint.alignment = .right
        projectButton.onPress = { [weak self] in self?.showProjectMenu() }
        baseButton.onPress = { [weak self] in self?.showBaseMenu() }
        projectButton.toolTip =
            isAvailable
            ? "The same workspace in another open project: one branch, folders side by side"
            : "Linked workspaces need a workspace Location outside the repository"
        [label, hint, baseLabel, projectButton, baseButton, note].forEach(addSubview)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What the request gets: the other project with its base, `nil` for none.
    var alsoIn: AlsoIn? {
        other.map { AlsoIn(projectRoot: $0.project.root, base: base) }
    }

    /// Fills the row from a request, as Try again… on a rolled back card does.
    func fill(from alsoIn: AlsoIn?) {
        guard let alsoIn, isAvailable, let store = project?.app?.project(at: alsoIn.projectRoot) else { return }
        choose(store, base: alsoIn.base)
    }

    /// Stops reading the other project's branches; the form is closing.
    func stop() {
        refsTask?.cancel()
    }

    private func update() {
        let name = other?.project.name
        projectButton.show(name: name ?? "none", muted: name == nil)
        projectButton.alphaValue = isAvailable ? 1 : AlsoInMetrics.disabledAlpha
        hint.isHidden = other != nil
        baseLabel.isHidden = other == nil
        baseButton.isHidden = other == nil
        note.isHidden = isAvailable
        if let other {
            let text = NSMutableAttributedString(
                string: "Based on ",
                attributes: [
                    .font: DesignTokens.Text.small.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor,
                ]
            )
            text.append(
                NSAttributedString(
                    string: "in \(other.project.name)",
                    attributes: [.font: DesignTokens.Text.small.nsFont, .foregroundColor: Theme.Color.textBody.nsColor]
                )
            )
            baseLabel.attributedStringValue = text
            let base = base ?? other.main.branch ?? "HEAD"
            let isWorkspace = other.workspaces.contains { $0.branch == base }
            let extra = base == other.main.branch ? "branch of its main folder" : (isWorkspace ? "workspace" : "")
            baseButton.show(name: base, extra: extra)
        }
        needsLayout = true
    }

    private func choose(_ store: ProjectStore?, base: String? = nil) {
        refsTask?.cancel()
        other = store
        self.base = store.map { base ?? $0.main.branch ?? "HEAD" }
        refs = []
        update()
        onChange?()
        guard let store else { return }
        refsTask = Task { [weak self, weak store] in
            guard let store else { return }
            let refs = await store.branchRefs()
            // Re-check after await: another project may have been picked meanwhile.
            guard !Task.isCancelled, let self, self.other === store else { return }
            self.refs = refs
        }
    }

    // MARK: - Menus

    /// "none", then every other open project with git.
    private func showProjectMenu() {
        guard isAvailable, let window, let project else { return }
        var none = MenuItem("none") { [weak self] in self?.choose(nil) }
        none.hint = "An ordinary workspace in \(project.project.name) only"
        none.isSelected = other == nil
        none.tick = other == nil
        var entries: [MenuEntry] = [.item(none)]
        let candidates = (project.app?.projects ?? []).filter { $0 !== project && $0.repository.isGit }
        if candidates.isEmpty {
            var empty = MenuItem("No other open project with git") {}
            empty.isEnabled = false
            empty.hint = "Open the other repository in Drakkar first"
            entries += [.divider, .item(empty)]
        } else {
            entries.append(.divider)
            for store in candidates {
                var item = MenuItem(store.project.name, icon: .folder) { [weak self, weak store] in
                    self?.choose(store)
                }
                item.note = store.main.branch
                item.hint = (store.project.root.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
                item.isSelected = other === store
                item.tick = other === store
                entries.append(.item(item))
            }
        }
        let menu = PopupMenu(entries, width: max(AlsoInMetrics.projectMenuWidth, projectButton.frame.width))
        projectButton.isOpen = true
        let anchor = projectButton.convert(projectButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in
            self?.projectButton.isOpen = false
        }
    }

    private func showBaseMenu() {
        guard let window, let other else { return }
        let entries = BaseBranchMenu(
            refs: refs,
            mainBranch: other.main.branch,
            mainNote: "its main folder",
            workspaceBranches: Set(other.workspaces.compactMap(\.branch))
        ).entries(selected: base) { [weak self] name in
            self?.base = name
            self?.update()
            self?.onChange?()
        }
        let menu = PopupMenu(
            entries,
            width: max(NewWorkspaceMetrics.menuMinWidth, baseButton.frame.width),
            searchPlaceholder: "Search branches"
        )
        baseButton.isOpen = true
        let anchor = baseButton.convert(baseButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in
            self?.baseButton.isOpen = false
        }
    }

    // MARK: - Layout

    func height(forWidth width: CGFloat) -> CGFloat {
        layoutRow(width: width, apply: false)
    }

    override func layout() {
        super.layout()
        _ = layoutRow(width: bounds.width, apply: true)
    }

    /// Lays the row out top-down from its own top; returns its height.
    private func layoutRow(width: CGFloat, apply: Bool) -> CGFloat {
        typealias Dims = NewWorkspaceMetrics
        let inset = Dims.inset
        func set(_ view: NSView, _ frame: NSRect) {
            if apply { view.frame = frame }
        }
        var y: CGFloat = 0
        let column = inset + AlsoInMetrics.projectWidth + Dims.columnGap
        set(label, NSRect(x: inset, y: y, width: AlsoInMetrics.projectWidth, height: Dims.line))
        set(
            hint,
            NSRect(x: width - inset - AlsoInMetrics.hintWidth, y: y, width: AlsoInMetrics.hintWidth, height: Dims.line)
        )
        set(baseLabel, NSRect(x: column, y: y, width: max(0, width - inset - column), height: Dims.line))
        y += Dims.line + Dims.labelGap
        set(projectButton, NSRect(x: inset, y: y, width: AlsoInMetrics.projectWidth, height: DesignTokens.Size.field))
        set(baseButton, NSRect(x: column, y: y, width: max(0, width - inset - column), height: DesignTokens.Size.field))
        y += DesignTokens.Size.field
        if !isAvailable {
            y += Dims.labelGap
            let noteHeight = note.fittingHeight(width: width - inset * 2)
            set(note, NSRect(x: inset, y: y, width: width - inset * 2, height: noteHeight))
            y += noteHeight
        }
        return y
    }
}

/// The entries of a Based on menu: the main folder's branch first, the other local branches, then
/// the remote ones.
struct BaseBranchMenu {
    var refs: [BranchRef]
    /// The branch of the project's main folder, listed first with `mainNote`.
    var mainBranch: String?
    var mainNote: String
    /// Branches that workspaces have checked out, noted as `workspace`.
    var workspaceBranches: Set<String>

    /// Returns the menu entries; `onPick` gets the chosen branch.
    func entries(selected: String?, onPick: @escaping (String) -> Void) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        let locals = refs.filter { $0.kind == .local }
        let remotes = refs.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }
        let ordered = locals.filter { $0.name == mainBranch } + locals.filter { $0.name != mainBranch }
        for (index, ref) in (ordered + remotes).enumerated() {
            if index == 1 || (index == ordered.count && !remotes.isEmpty && index > 1) { entries.append(.divider) }
            var item = MenuItem(ref.name, icon: .branch) { onPick(ref.name) }
            item.monoTitle = true
            item.iconColor = Theme.Color.statusRemote
            item.isSelected = ref.name == selected
            if ref.name == mainBranch {
                item.note = mainNote + " · " + String(ref.target.prefix(7))
            } else if workspaceBranches.contains(ref.name) {
                item.note = "workspace"
                item.hint = "Committed work of that workspace"
            }
            entries.append(.item(item))
        }
        return entries
    }
}
