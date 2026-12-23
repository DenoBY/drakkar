import AppKit
import DrakkarCore
import DrakkarState

/// The menus over the changed files: the target, the base and the project.
extension ReviewPanelView {
    /// Opens the list of targets under the chip: your branch, the workspaces, then external worktrees.
    func showTargets() {
        guard let project = screen.project, let window else { return }
        let menu = ReviewTargetMenu(project: project, store: store) { [weak store] workspace in
            store?.pick(workspace)
        }
        chip.isOn = true
        let anchor = chip.convert(chip.bounds, to: nil)
        menu.show(in: window, below: anchor) { [weak chip] in chip?.isOn = false }
    }

    /// The "vs" side of the switch: it switches to "vs", or, already there, opens the base list; the projects
    /// of several shown together pick their bases on their own rows instead.
    func pressBase(_ anchor: NSView) {
        if store.comparison != .sinceBase {
            store.compare(.sinceBase)
        } else if store.compareLabel?.opensBaseList == true {
            Task { await showBaseMenu(from: anchor) }
        }
    }

    /// The list of projects under the picker: All projects, then each project with the lines it adds and removes in
    /// the comparison shown, ✓ at the one shown.
    func showProjectMenu() {
        guard let window else { return }
        let shown = store.shownProject
        let font = DesignTokens.Text.monoSmall.nsFont
        func item(_ title: String, prefix: String?, additions: Int, deletions: Int, icon: Bool) -> MenuEntry {
            var item = MenuItem(title, icon: icon ? .folder : nil) { [weak store] in store?.pickProject(prefix) }
            if !icon { item.makeLeading = { NSView() } }
            item.tick = shown == prefix
            item.isCurrent = shown == prefix
            let counts = ReviewTargetLook.counts(additions, deletions, font: font)
            item.note = counts.string
            item.noteRuns = counts
            return .item(item)
        }
        let all = store.targetGroups
        var entries = [
            item("All projects", prefix: nil, additions: all.additions, deletions: all.deletions, icon: false),
            .divider,
        ]
        entries += store.projectChoices.map {
            item($0.name, prefix: $0.prefix, additions: $0.additions, deletions: $0.deletions, icon: true)
        }
        let picker = fileList.projectPicker
        picker.isOn = true
        let anchor = picker.convert(picker.bounds, to: nil)
        PopupMenu(entries, width: ReviewMetrics.projectMenuWidth)
            .show(in: window, anchor: anchor, placement: .belowTrailing) { [weak picker] in picker?.isOn = false }
    }

    /// The base list under "vs": the found base with where it comes from, then the other branches.
    ///
    /// - Parameters:
    ///   - anchor: The view the list opens under.
    ///   - prefix: The project of a copy of several whose row's `vs <base> ▾` opened it; `nil` for the switch's.
    func showBaseMenu(from anchor: NSView, project prefix: String? = nil) async {
        guard let list = await store.baseList(inProject: prefix), let window = anchor.window else { return }
        let current = list.current
        func item(_ name: String, note: String?) -> MenuEntry {
            var item = MenuItem(name, icon: .branch) { [weak store] in
                if let prefix { store?.pickBase(name, inProject: prefix) } else { store?.pickBase(name) }
            }
            item.iconColor = Theme.Color.statusRemote
            item.titleLook.isMono = true
            item.note = note
            item.noteColor = name == current ? Theme.Color.textBody : Theme.Color.textMuted
            item.tick = name == current
            item.nesting.indent = DesignTokens.Space.s8
            return .item(item)
        }
        var entries: [MenuEntry] = []
        if let found = list.found {
            entries += [.header("FOUND"), item(found.name, note: found.note)]
        }
        if !list.branches.isEmpty {
            entries.append(.header("BRANCHES"))
            entries += list.branches.map { item($0.name, note: nil) }
        }
        let menu = PopupMenu(
            entries,
            width: ReviewMetrics.compareMenuWidth,
            searchPlaceholder: "Search branches",
            footnote: "A picked base stays for this branch until the project is closed."
        )
        menu.show(in: window, anchor: anchor.convert(anchor.bounds, to: nil), placement: .belowTrailing)
    }
}
