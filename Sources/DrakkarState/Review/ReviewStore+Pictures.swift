import DrakkarCore
import DrakkarModel
import Foundation

/// One version of a changed image or PDF as Review read it.
package nonisolated enum ReviewPictureSide: Sendable, Hashable {
    /// The file's bytes, no more than ``PictureKind/largestRead``.
    case bytes(Data)
    /// Larger than Review reads; the size when it is known, `nil` for a version in git, which is read only up to
    /// the limit.
    case tooLarge(bytes: Int?)
    /// Not read: gone since the changes were listed, or the read failed.
    case unread
}

/// The versions of a changed image or PDF that Review shows in place of its lines, as Files shows the file.
package nonisolated struct ReviewPictures: Sendable, Hashable {
    /// How the versions are shown: an image or a PDF; an SVG is text and has lines.
    package var kind: PictureKind
    /// The version before the change; `nil` for a file the change adds.
    package var before: ReviewPictureSide?
    /// The version after the change; `nil` for a file the change deletes.
    package var after: ReviewPictureSide?

    package init(kind: PictureKind, before: ReviewPictureSide?, after: ReviewPictureSide?) {
        self.kind = kind
        self.before = before
        self.after = after
    }

    /// Which versions a change has: an added or untracked file only the new one, a deleted file only the old one,
    /// any other both.
    static func versions(of change: FileChangeKind) -> (before: Bool, after: Bool) {
        switch change {
        case .added, .untracked: (false, true)
        case .deleted: (true, false)
        case .modified, .renamed, .copied, .conflicted: (true, true)
        }
    }

    /// Reads a version of a picture in git, no more than the picture viewer reads.
    static func read(_ path: String, at revision: String, in folder: URL, git: any GitClient) async
        -> ReviewPictureSide
    {
        do {
            // One byte past the limit tells a larger file without reading it whole.
            let limit = PictureKind.largestRead
            guard let data = try await git.fileContents(path, at: .ref(revision), in: folder, readingAtMost: limit + 1)
            else { return .unread }
            return data.count > limit ? .tooLarge(bytes: nil) : .bytes(data)
        } catch {
            log.error("A picture in git unreadable", error: error)
            return .unread
        }
    }

    private static let log = DrakkarLog(.git)
}

/// Changed images and PDFs in Review: their versions read for the picture viewer, the old one from git and the new
/// one from the copy's disk or the commit shown, both through the host of the place's machine.
extension ReviewStore {
    /// True for a changed image or PDF without lines, which Review shows as pictures; the file types are the ones
    /// Files opens in its picture viewer.
    nonisolated static func showsPictures(_ file: ReviewFile) -> Bool {
        file.unreadable != nil && PictureKind.of(file.path)?.isViewOnly == true
    }

    /// Reads the versions of a changed image or PDF the comparison shown has.
    ///
    /// The old version is the commit's parent for a commit, HEAD for uncommitted changes, and the fork point from
    /// the base in "vs"; the new one is the commit's, or the file on disk.
    ///
    /// - Parameters:
    ///   - file: The changed file; a renamed one is read at its old path before the change.
    ///   - target: The copy reviewed.
    ///   - commit: The commit shown, `nil` for the copy's own changes.
    /// - Returns: The versions, `nil` when the review has no project.
    func readPictures(of file: ReviewFile, in target: WorkspaceModel, commit: Commit?) async -> ReviewPictures? {
        guard let project, let kind = PictureKind.of(file.path) else { return nil }
        let git = project.services.git
        let place = commit.map { commitPlace(of: $0, in: target) } ?? copyPlace(of: file.path, in: target)
        let versions = ReviewPictures.versions(of: file.kind)
        var before: ReviewPictureSide?
        if versions.before {
            let path = place.path(of: file.oldPath ?? file.path)
            before =
                if let revision = await revisionBefore(commit: commit, in: target, place: place, git: git) {
                    await ReviewPictures.read(path, at: revision, in: place.folder, git: git)
                } else {
                    .unread
                }
        }
        var after: ReviewPictureSide?
        if versions.after {
            after =
                if let commit {
                    await ReviewPictures.read(place.path(of: file.path), at: commit.hash, in: place.folder, git: git)
                } else {
                    await diskPicture(target.path.appending(path: file.path))
                }
        }
        return ReviewPictures(kind: kind, before: before, after: after)
    }

    /// The project of the copy that holds `path`, the copy itself in a copy of one repository.
    private func copyPlace(of path: String, in target: WorkspaceModel) -> CopyProject {
        CopyProject.project(of: path, in: targetProjects)
            ?? CopyProject(name: "", prefix: "", folder: target.path, root: target.path)
    }

    /// The revision the changes shown start from in `place`; `nil` when the fork point from the base is not found.
    private func revisionBefore(
        commit: Commit?,
        in target: WorkspaceModel,
        place: CopyProject,
        git: any GitClient
    ) async -> String? {
        if let commit {
            // A merge's group of another parent in the Git log shows the commit against that parent.
            return memory.openCommits[Self.key(target)]?.parent ?? "\(commit.hash)^"
        }
        let base = targetProjects.isEmpty ? compareBase : slice(of: place.prefix)?.compareBase
        guard comparison == .sinceBase, let base else { return "HEAD" }
        do {
            return try await git.mergeBase(base, "HEAD", in: place.folder)
        } catch {
            Self.log.error("Review failed to find the fork point of a picture", error: error)
            return nil
        }
    }

    /// Reads the version of a picture on the copy's disk, no more than the picture viewer reads.
    private func diskPicture(_ url: URL) async -> ReviewPictureSide {
        guard let services else { return .unread }
        let limit = PictureKind.largestRead
        do {
            // Sized first: a larger file need not be read at all.
            if let size = try await services.fileSize(url), size > limit { return .tooLarge(bytes: size) }
            guard let data = try await services.readFile(url) else { return .unread }
            return data.count > limit ? .tooLarge(bytes: data.count) : .bytes(data)
        } catch {
            Self.log.error("Review failed to read a picture", error: error)
            return .unread
        }
    }
}
