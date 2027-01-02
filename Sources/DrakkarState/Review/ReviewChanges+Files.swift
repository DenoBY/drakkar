import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The contents of changed files, read for their tabs: lines, and the versions of images and PDFs.
extension ReviewChanges {
    func readLines(_ path: String, isText: Bool) async -> [String]? {
        guard isText else { return nil }
        do {
            guard let data = try await delegate?.services?.readFile(copy.path.appending(path: path)) else { return nil }
            return await Self.utf8Lines(of: data)
        } catch {
            ReviewStore.log.error("Review failed to read a file", error: error)
            return nil
        }
    }

    /// The lines of UTF-8 file contents, `nil` when they are not UTF-8; decoded off the main actor.
    @concurrent
    private nonisolated static func utf8Lines(of data: Data) async -> [String]? {
        String(data: data, encoding: .utf8).map(ReviewStore.lines(of:))
    }

    func readLines(_ path: String, at revision: String, isText: Bool) async -> [String]? {
        guard isText, let project = delegate?.project else { return nil }
        let place = filePlace(of: path)
        do {
            let data = try await project.services.git.fileContents(
                place.path(of: path),
                at: .ref(revision),
                in: place.folder,
                // A file past what the diff shows is read no further.
                readingAtMost: GitFileText.byteLimit + 1
            )
            return data == nil ? [] : GitFileText(data: data).lines
        } catch {
            ReviewStore.log.error("Review failed to read a file of a commit", error: error)
            return nil
        }
    }

    /// Reads the versions of a changed image or PDF the comparison shown has.
    ///
    /// The old version is the commit's parent for a commit, HEAD for uncommitted changes, and the fork point of the two
    /// branches in "vs"; the new one is the commit's or the branch's, or the file on disk.
    ///
    /// - Parameter file: The changed file; a renamed one is read at its old path before the change.
    /// - Returns: The versions, `nil` when the review has no project.
    func readPictures(of file: ReviewFile) async -> ReviewPictures? {
        guard let project = delegate?.project, let kind = PictureKind.of(file.path) else { return nil }
        let git = project.services.git
        let place = filePlace(of: file.path)
        let versions = ReviewPictures.versions(of: file.kind)
        var before: ReviewPictureSide?
        if versions.before {
            let path = place.path(of: file.oldPath ?? file.path)
            before =
                if let revision = await revisionBefore(in: place, git: git) {
                    await ReviewPictures.read(path, at: revision, in: place.folder, git: git)
                } else {
                    .unread
                }
        }
        var after: ReviewPictureSide?
        if versions.after {
            after =
                if let revision = commit?.hash ?? branchSpan?.tip {
                    await ReviewPictures.read(place.path(of: file.path), at: revision, in: place.folder, git: git)
                } else {
                    await diskPicture(copy.path.appending(path: file.path))
                }
        }
        return ReviewPictures(kind: kind, before: before, after: after)
    }

    private func filePlace(of path: String) -> CopyProject {
        if let commit, let delegate { return delegate.commitPlace(of: commit, in: copy) }
        return CopyProject.project(of: path, in: places)
            ?? CopyProject(name: "", prefix: "", folder: copy.path, root: copy.path)
    }

    /// The revision the changes shown start from in `place`; `nil` when the fork point from the base is not found.
    private func revisionBefore(in place: CopyProject, git: any GitClient) async -> String? {
        if let commit {
            // A merge's group of another parent in the Git log shows the commit against that parent.
            return openCommit?.parent ?? "\(commit.hash)^"
        }
        if let branchSpan { return branchSpan.fork }
        let base = places.isEmpty ? compareBase : slice(of: place.prefix)?.compareBase
        guard comparison == .sinceBase, let base else { return "HEAD" }
        do {
            return try await git.mergeBase(base, "HEAD", in: place.folder)
        } catch {
            ReviewStore.log.error("Review failed to find the fork point of a picture", error: error)
            return nil
        }
    }

    /// Reads the version of a picture on the copy's disk, no more than the picture viewer reads.
    private func diskPicture(_ url: URL) async -> ReviewPictureSide {
        guard let services = delegate?.services else { return .unread }
        let limit = PictureKind.largestRead
        do {
            // Sized first: a larger file need not be read at all.
            if let size = try await services.fileSize(url), size > limit { return .tooLarge(bytes: size) }
            guard let data = try await services.readFile(url) else { return .unread }
            return data.count > limit ? .tooLarge(bytes: data.count) : .bytes(data)
        } catch {
            ReviewStore.log.error("Review failed to read a picture", error: error)
            return .unread
        }
    }
}
