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
}
