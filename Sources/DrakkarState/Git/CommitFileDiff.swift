import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

@MainActor
package protocol CommitFileDiffProject: AnyObject {
    var gitClient: any GitClient { get }
    func repositoryFolder(of name: String?) -> URL?
}

extension ProjectStore: CommitFileDiffProject {}

/// What the tab of a file of a commit shows: the commit and the file's diff in it, read once.
///
/// A commit does not change, so nothing reads it again; a tab brought back after a launch finds its commit gone when
/// a rebase or a deleted branch took it.
@Observable
@MainActor
package final class CommitFileDiff {
    /// Where the read is.
    package enum Phase: Equatable {
        case loading
        case shown(Shown)
        /// The repository no longer has the commit.
        case missing
        /// Git could not read it; the message says why.
        case failed(String)
    }

    /// The commit and its file's diff.
    package struct Shown: Equatable {
        package var commit: Commit
        package var file: ReviewFile
        package var diff: FileDiff
        /// The file as the commit left it, for Whole file and Final; `nil` when it is not text or not read.
        package var newFileLines: [String]?
        /// The versions of a changed image or PDF, shown in place of its lines; `nil` for any other file.
        package var pictures: ReviewPictures?
    }

    package let file: CommitFileTab
    package private(set) var phase = Phase.loading
    private weak var project: (any CommitFileDiffProject)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// Creates the diff of `file`, read from the repository of `project` that holds its commit.
    package init(_ file: CommitFileTab, project: any CommitFileDiffProject) {
        self.file = file
        self.project = project
    }

    isolated deinit {
        loadTask?.cancel()
    }

    /// Reads the commit and the file once; a read started already goes on.
    package func load() {
        guard loadTask == nil else { return }
        loadTask = Task { [weak self] in await self?.read() }
    }

    private func read() async {
        guard let project, let folder = project.repositoryFolder(of: file.project) else {
            phase = .missing
            return
        }
        let git = project.gitClient
        let file = file
        do {
            guard try await git.revision("\(file.hash)^{commit}", in: folder) != nil else {
                phase = .missing
                return
            }
            let hash = file.hash
            let read = try await git.log(LogQuery(scope: .revisions([hash]), limit: 1), in: folder)
            let commit = read.first { $0.hash == hash }
            let target: DiffTarget = file.parent.map { .commitAgainst(hash, parent: $0) } ?? .commit(hash)
            let diffs = try await git.diff(target, paths: [], contextLines: ReviewStore.contextLines, in: folder)
            guard let commit, let diff = diffs.first(where: { $0.change.path == file.path }) else {
                phase = .failed("\(file.path) is not in commit \(file.shortHash)")
                return
            }
            let lines = await Self.lines(of: diff, at: hash, in: folder, git: git)
            let changed = ReviewFile(diff)
            let pictures =
                ReviewStore.showsPictures(changed)
                ? await Self.pictures(of: changed, in: file, folder: folder, git: git) : nil
            guard !Task.isCancelled else { return }
            phase = .shown(
                Shown(commit: commit, file: changed, diff: diff, newFileLines: lines, pictures: pictures)
            )
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            Self.log.error("A file of a commit unreadable", error: error)
            phase = .failed(ErrorText.of(error))
        }
    }

    /// The lines of the file `diff` shows as the commit at `hash` left it: none for a deleted file, `nil` when they
    /// are not text or not read, and the diff shows its changes alone, as Review does.
    private static func lines(of diff: FileDiff, at hash: String, in folder: URL, git: any GitClient) async -> [String]?
    {
        if diff.change.kind == .deleted { return [] }
        guard diff.unreadable == nil else { return nil }
        do {
            let data = try await git.fileContents(
                diff.change.path,
                at: .ref(hash),
                in: folder,
                // A file past what the diff shows is read no further.
                readingAtMost: GitFileText.byteLimit + 1
            )
            return GitFileText(data: data).lines
        } catch is CancellationError {
            return nil
        } catch {
            log.error("Lines of a file of a commit unreadable", error: error)
            return nil
        }
    }

    /// Reads the versions of a changed image or PDF: before at the parent the tab compares against, at the old
    /// path of a renamed file, and after at the commit.
    private static func pictures(
        of changed: ReviewFile,
        in tab: CommitFileTab,
        folder: URL,
        git: any GitClient
    ) async -> ReviewPictures? {
        guard let kind = PictureKind.of(changed.path) else { return nil }
        let versions = ReviewPictures.versions(of: changed.kind)
        let parent = tab.parent ?? "\(tab.hash)^"
        let before =
            versions.before
            ? await ReviewPictures.read(changed.oldPath ?? changed.path, at: parent, in: folder, git: git) : nil
        let after =
            versions.after ? await ReviewPictures.read(changed.path, at: tab.hash, in: folder, git: git) : nil
        return ReviewPictures(kind: kind, before: before, after: after)
    }

    private static let log = DrakkarLog(.git)
}
