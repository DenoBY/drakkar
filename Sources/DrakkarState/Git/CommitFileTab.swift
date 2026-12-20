import DrakkarModel
import DrakkarServices
import Foundation

/// A file of a commit shown in a tab of its own: its diff at that commit, read-only.
///
/// The same file of the same commit against the same parent is one tab: opening it again brings that tab forward.
package struct CommitFileTab: Sendable, Hashable {
    /// The ``CustomTabContent/kind`` of its tab.
    package static let kind = "commit-diff"

    /// The commit's whole hash.
    package var hash: String
    /// The file's path in the commit's repository.
    package var path: String
    /// The parent of a merge commit the diff is against, from its group in the Git log; `nil` for its first parent.
    package var parent: String?
    /// The project of a folder of several repositories the commit is from; `nil` in a single repository.
    package var project: String?
    /// The commit's subject, for the tab's tooltip.
    package var subject: String

    package init(hash: String, path: String, parent: String? = nil, project: String? = nil, subject: String) {
        self.hash = hash
        self.path = path
        self.parent = parent
        self.project = project
        self.subject = subject
    }

    /// The file `path` of `commit`, against `parent` of a merge.
    package init(commit: Commit, path: String, parent: String? = nil) {
        self.init(hash: commit.hash, path: path, parent: parent, project: commit.project, subject: commit.subject)
    }

    /// The file of the tab `content`; `nil` for a tab of another kind.
    package init?(_ content: CustomTabContent) {
        guard content.kind == Self.kind else { return nil }
        let parts = content.key.split(separator: Self.separator, maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count == 5, !parts[0].isEmpty, !parts[4].isEmpty else { return nil }
        hash = String(parts[0])
        parent = parts[1].isEmpty ? nil : String(parts[1])
        project = parts[2].isEmpty ? nil : String(parts[2])
        subject = String(parts[3])
        path = String(parts[4])
    }

    /// The file's name without its folder.
    package var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The commit's hash as the tab and the status bar show it.
    package var shortHash: String {
        GitText.short(hash)
    }

    /// The tab's tooltip: `daemon/session.py · a41c9e2 feat(daemon): ring buffer per session`.
    package var toolTip: String {
        "\(path) · \(shortHash) \(subject)"
    }

    /// The content of its tab, titled with the file's name.
    package var content: CustomTabContent {
        // The subject is the hash's, so it tells no two tabs apart; it rides along for the tooltip. The path goes
        // last: only it may hold the separator.
        let subject = subject.replacing(String(Self.separator), with: " ")
        let key = [hash, parent ?? "", project ?? "", subject, path].joined(separator: String(Self.separator))
        return CustomTabContent(kind: Self.kind, key: key, title: name)
    }

    private static let separator: Character = "\u{1F}"

    /// The tab as the next launch opens it again.
    var layout: CommitDiffLayout {
        CommitDiffLayout(hash: hash, path: path, parent: parent, project: project, subject: subject)
    }

    /// The tab saved as `layout`.
    init(_ layout: CommitDiffLayout) {
        self.init(
            hash: layout.hash,
            path: layout.path,
            parent: layout.parent,
            project: layout.project,
            subject: layout.subject
        )
    }
}

extension TabModel {
    /// The file of a commit the tab shows; `nil` for any other tab.
    package var commitFile: CommitFileTab? {
        guard case .custom(let content) = content else { return nil }
        return CommitFileTab(content)
    }
}

extension ProjectTabs {
    /// Opens the diff of a file of a commit in a tab at the end of the strip, or brings its tab forward when it is
    /// open; the window shows Workspaces with it, the Inbox closing as on a click on a tab.
    @discardableResult
    package func openCommitFile(_ file: CommitFileTab) -> TabModel {
        viewState.closeInbox()
        return openCustomTab(file.content)
    }

    /// The files of commits open in tabs, in the strip's order, as they are saved.
    var commitFileLayouts: (tabs: [CommitDiffLayout], selected: Int?) {
        let files = model.orderedTabs.compactMap { tab in tab.commitFile.map { (tab.id, $0) } }
        return (files.map(\.1.layout), files.firstIndex { $0.0 == model.activeTabID })
    }

    /// Puts the saved tabs of files of commits back at the end of the strip.
    ///
    /// - Returns: The tab the window showed, when it was one of them.
    func reopenCommitFiles(_ layouts: [CommitDiffLayout], selected: Int?) -> TabModel? {
        var shown: TabModel?
        for (index, layout) in layouts.enumerated() {
            let content = CommitFileTab(layout).content
            let isOpen = model.tabs.contains {
                if case .custom(let existing) = $0.content { return existing.key == content.key }
                return false
            }
            guard !isOpen else { continue }
            let tab = TabModel(workspacePath: model.main.path, content: .custom(content))
            model.tabs.append(tab)
            if index == selected { shown = tab }
        }
        return shown
    }
}
