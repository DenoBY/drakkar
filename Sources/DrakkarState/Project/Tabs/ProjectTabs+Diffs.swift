import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectTabs {
    /// Shows the diff `content` in the preview tab, in place of the one there, or brings its own tab forward when it is
    /// open; the window shows Workspaces with it, the Inbox closing as on a click on a tab.
    ///
    /// - Parameters:
    ///   - content: The diff of a changed file or of a file of a commit.
    ///   - keeps: Keeps its tab: the next diff opens in another one.
    ///   - copy: The copy whose row the sidebar selects with the tab; `nil` for the one selected now.
    ///   - takesKeyboard: False to leave the keyboard in the list the file was picked in.
    /// - Returns: The tab.
    @discardableResult
    package func showDiff(
        _ content: CustomTabContent,
        keeps: Bool = false,
        in copy: WorkspaceModel? = nil,
        takesKeyboard: Bool = true
    ) -> TabModel {
        viewState.closeInbox()
        let folder = (copy ?? shownCopy).path
        let tab: TabModel
        if let open = model.tabs.first(where: { $0.content == .custom(content) }) {
            tab = open
        } else if let preview = model.tabs.first(where: \.isPreview) {
            preview.content = .custom(content)
            preview.workspacePath = folder
            tab = preview
        } else {
            // One preview in the whole strip: another place's gives way to this one.
            for other in delegate?.otherPlaceTabs ?? [] {
                other.model.tabs.filter(\.isPreview).forEach(other.removeTab)
            }
            tab = TabModel(workspacePath: folder, content: .custom(content))
            tab.isPreview = true
            model.tabs.append(tab)
        }
        if keeps { tab.isPreview = false }
        activate(tab, takesKeyboard: takesKeyboard)
        return tab
    }

    /// Opens the diff of a file of a commit from the Git log, as ``showDiff(_:keeps:in:takesKeyboard:)`` does.
    @discardableResult
    package func openCommitFile(_ file: CommitFileTab, keeps: Bool = false) -> TabModel {
        showDiff(file.content, keeps: keeps)
    }

    /// Keeps the diff of the preview tab open: the next one opens in a tab of its own.
    package func keep(_ tab: TabModel) {
        guard tab.isPreview else { return }
        tab.isPreview = false
        app?.scheduleSave()
    }

    /// Selects the row of `workspace` with its last terminal tab; nothing changes while one of its tabs is in front, or
    /// when it has none.
    package func bringForward(_ workspace: WorkspaceModel) {
        guard shownCopy !== workspace else { return }
        _ = clickRow(workspace)
    }

    /// Closes the diffs of files of the copies at the normalized paths `keys`, which go; another diff opened from one
    /// of them stays, on the main checkout's row.
    func closeDiffs(ofCopies keys: Set<String>) {
        for tab in model.tabs where tab.isDiff {
            if let copy = tab.reviewDiff?.copy, keys.contains(PathKey.normalized(copy)) {
                removeTab(tab)
            } else if keys.contains(PathKey.normalized(tab.workspacePath)) {
                tab.workspacePath = model.main.path
            }
        }
    }

    /// The copy of the tab in front, whose row the sidebar selects; the main checkout without a tab.
    var shownCopy: WorkspaceModel {
        model.activeTab.map(workspace(of:)) ?? model.main
    }

    /// The tabs of diffs as they are saved, in the strip's order, and which of them is in front.
    var diffLayouts: (tabs: [DiffTabLayout], selected: Int?) {
        let diffs = model.orderedTabs.compactMap { tab in tab.diffLayout.map { (tab.id, $0) } }
        return (diffs.map(\.1), diffs.firstIndex { $0.0 == model.activeTabID })
    }

    /// Puts the saved tabs of diffs back at the end of the strip.
    ///
    /// - Returns: The tab the window showed, when it was one of them.
    func reopenDiffs(_ layouts: [DiffTabLayout], selected: Int?) -> TabModel? {
        var shown: TabModel?
        for (index, layout) in layouts.enumerated() {
            let content = layout.tab
            guard !model.tabs.contains(where: { $0.content == .custom(content) }) else { continue }
            let folder = layout.openedFrom.flatMap { delegate?.workspace(at: $0) } ?? model.main
            let tab = TabModel(workspacePath: folder.path, content: .custom(content))
            tab.isPreview = layout.isPreview && !model.tabs.contains(where: \.isPreview)
            model.tabs.append(tab)
            if index == selected { shown = tab }
        }
        return shown
    }
}
