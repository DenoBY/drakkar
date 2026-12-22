import AppKit
import DrakkarModel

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
            item.titleLook.isMono = true
            item.iconColor = Theme.Color.statusRemote
            item.tick = ref.name == selected
            if ref.name == mainBranch {
                item.note = mainNote + " · " + String(ref.target.prefix(7))
            } else if workspaceBranches.contains(ref.name) {
                item.note = "workspace"
            }
            entries.append(.item(item))
        }
        return entries
    }
}
