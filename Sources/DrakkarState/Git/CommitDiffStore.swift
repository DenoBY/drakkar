import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The commit diff tab: what one commit did to one file, with Prev and Next file.
///
/// A project has one such tab; opening another file shows it in the same tab.
@Observable
package final class CommitDiffStore {
    /// The project; weak, so a closed project is freed while its tab model is still kept.
    package private(set) weak var project: ProjectStore?
    package private(set) var commit: Commit?
    /// Files of the commit, in git's order.
    package private(set) var files: [GitFileEntry] = []
    package private(set) var path: String?
    /// The diff of the file, `nil` while it loads.
    package private(set) var diff: FileDiff?
    /// The file's lines after the commit, for folded context; `nil` for binary or large files.
    package private(set) var newLines: [String]?
    package private(set) var error: String?

    @ObservationIgnored private var generation = 0
    /// The commit ``files`` belong to; set only once they are read, so a failed read is tried again.
    @ObservationIgnored private var filesHash: String?

    private static let contextLines = 3

    /// Creates an empty tab model; ``open(_:path:)`` fills it.
    package init(project: ProjectStore) {
        self.project = project
    }

    /// The tab's key: one commit diff tab per project.
    package static let tabKind = "commit-diff"

    /// The shown file.
    package var file: GitFileEntry? {
        files.first { $0.path == path }
    }

    /// Position of the shown file, 0-based.
    package var index: Int? {
        files.firstIndex { $0.path == path }
    }

    /// Shows `path` of `commit`, a path in the commit's repository: its project's in a folder of several.
    package func open(_ commit: Commit, path: String) async {
        generation += 1
        let current = generation
        guard let project, let root = project.repositoryFolder(of: commit.project) else { return }
        let git = project.services.git
        self.commit = commit
        if filesHash != commit.hash {
            files = []
            do {
                let all = try await git.changedFiles(.commit(commit.hash), in: root)
                guard current == generation else { return }
                files = all.map(GitFileEntry.init(change:))
                filesHash = commit.hash
            } catch {
                guard current == generation else { return }
                self.error = ProjectStore.message(of: error)
            }
        }
        self.path = path
        diff = nil
        newLines = nil
        let entry = files.first { $0.path == path }
        let paths = [path] + (entry?.oldPath.map { [$0] } ?? [])
        do {
            let fileDiff = try await git.diff(
                .commit(commit.hash),
                paths: paths,
                contextLines: Self.contextLines,
                in: root
            )
            .first { $0.change.path == path }
            // A file past what the view shows is read no further.
            let data =
                entry?.kind == .deleted
                ? nil
                : try await git.fileContents(
                    path,
                    at: .ref(commit.hash),
                    in: root,
                    readingAtMost: GitFileText.byteLimit + 1
                )
            // Re-check after await: Prev or Next may have moved on meanwhile.
            guard current == generation else { return }
            diff = fileDiff ?? FileDiff(change: FileChange(path: path, kind: entry?.kind ?? .modified), hunks: [])
            newLines = entry?.kind == .deleted ? [] : GitFileText(data: data).lines
            error = nil
        } catch {
            guard current == generation else { return }
            self.error = ProjectStore.message(of: error)
        }
    }

    /// Shows the previous (`-1`) or next (`1`) file of the commit.
    package func step(by offset: Int) async {
        guard let commit, let index else { return }
        let target = index + offset
        guard files.indices.contains(target) else { return }
        await open(commit, path: files[target].path)
    }

    /// The tab's title: `ring_buffer.py · a41c9e2`.
    package static func title(path: String, hash: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return "\(name) · \(GitText.short(hash))"
    }
}
