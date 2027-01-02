import DrakkarModel
import DrakkarServices
import Foundation

/// A changed file of a working copy, or of a commit or another branch Review shows in it, in a tab of its own.
///
/// The same file of the same changes is one tab. Its notes are the copy's: the tab only shows them.
package struct ReviewDiffTab: Sendable, Hashable {
    /// The ``CustomTabContent/kind`` of its tab.
    package static let kind = "review-diff"

    /// Root of the copy.
    package var copy: URL
    /// The file's path from the copy's root.
    package var path: String
    package var commit: ShownCommit?
    package var branch: ReviewedBranch?

    package var isOfOwnChanges: Bool { commit == nil && branch == nil }

    /// A commit Review shows in a copy, against one of its parents.
    package struct ShownCommit: Sendable, Hashable {
        package var hash: String
        /// The parent of a merge commit it is shown against; `nil` for its first parent.
        package var parent: String?

        package init(hash: String, parent: String? = nil) {
            self.hash = hash
            self.parent = parent
        }
    }

    package init(copy: URL, path: String, commit: ShownCommit? = nil, branch: ReviewedBranch? = nil) {
        self.copy = copy
        self.path = path
        self.commit = commit
        self.branch = branch
    }

    /// The file of the tab `content`; `nil` for a tab of another kind.
    package init?(_ content: CustomTabContent) {
        guard content.kind == Self.kind else { return nil }
        let parts = content.key.split(separator: Self.separator, maxSplits: 5, omittingEmptySubsequences: false)
        guard parts.count == 6, !parts[0].isEmpty, !parts[5].isEmpty else { return nil }
        copy = URL(filePath: String(parts[0]), directoryHint: .isDirectory)
        if !parts[1].isEmpty {
            commit = ShownCommit(hash: String(parts[1]), parent: parts[2].isEmpty ? nil : String(parts[2]))
        }
        if !parts[3].isEmpty { branch = ReviewedBranch(name: String(parts[3]), project: String(parts[4])) }
        path = String(parts[5])
    }

    package var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The content of its tab, titled with the file's name.
    package var content: CustomTabContent {
        // The path goes last: only it may hold the separator.
        let key = [
            copy.path(percentEncoded: false), commit?.hash ?? "", commit?.parent ?? "", branch?.name ?? "",
            branch?.project ?? "", path,
        ]
        return CustomTabContent(kind: Self.kind, key: key.joined(separator: String(Self.separator)), title: name)
    }

    private static let separator: Character = "\u{1F}"
}

extension TabModel {
    /// The changed file the tab shows the diff of; `nil` for any other tab.
    package var reviewDiff: ReviewDiffTab? {
        guard case .custom(let content) = content else { return nil }
        return ReviewDiffTab(content)
    }

    /// True for a tab of a diff, a copy's or a commit's.
    package var isDiff: Bool {
        guard case .custom(let content) = content else { return false }
        return content.kind == ReviewDiffTab.kind || content.kind == CommitFileTab.kind
    }

    /// The tab of a diff as it is saved; `nil` for any other tab and for a commit or another branch shown in Review,
    /// which do not outlive the project.
    var diffLayout: DiffTabLayout? {
        if let commit = commitFile {
            return DiffTabLayout(.commit(commit.layout), openedFrom: workspacePath, isPreview: isPreview)
        }
        guard let diff = reviewDiff, diff.isOfOwnChanges else { return nil }
        return DiffTabLayout(
            .changes(copy: diff.copy, path: diff.path),
            openedFrom: workspacePath,
            isPreview: isPreview
        )
    }
}

extension DiffTabLayout {
    var tab: CustomTabContent {
        switch content {
        case .changes(let copy, let path): ReviewDiffTab(copy: copy, path: path).content
        case .commit(let commit): CommitFileTab(commit).content
        }
    }
}
