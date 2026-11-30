import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review of changed images and PDFs")
struct ReviewPicturesTests {
    /// Bytes git and the disk hold of a picture; the store does not decode them.
    private static let old = "old\u{0}png"
    private static let new = Data("new\u{0}png".utf8)

    private static func binary(_ path: String, _ kind: FileChangeKind, oldPath: String? = nil) -> FileDiff {
        FileDiff(change: FileChange(path: path, oldPath: oldPath, kind: kind), hunks: [], isBinary: true)
    }

    private func shown(_ path: String, in repository: ReviewRepository, copy: Copy = .main) async -> ReviewSelection? {
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let target = copy == .main ? project.main : project.workspaces.first
        guard let target else { return nil }
        review.review(target)
        _ = await eventually { !review.isLoading && review.target === target && !review.files.isEmpty }
        review.select(path)
        _ = await eventually { review.selection?.file.path == path }
        return review.selection
    }

    private enum Copy {
        case main
        case workspace
    }

    @Test("An image changed but not committed shows HEAD's version before and the disk's after")
    func uncommittedImage() async throws {
        var repository = ReviewRepository()
        repository.diffs = [Self.binary("assets/logo.png", .modified)]
        repository.commitFiles["HEAD:assets/logo.png"] = Self.old
        repository.fileBytes["logo.png"] = Self.new
        let selection = try #require(await shown("assets/logo.png", in: repository))
        let pictures = try #require(selection.pictures)
        #expect(pictures.kind == .raster)
        #expect(pictures.before == .bytes(Data(Self.old.utf8)))
        #expect(pictures.after == .bytes(Self.new))
    }

    @Test("A workspace's image shows the version where its branch left the base before")
    func sinceBaseImage() async throws {
        var repository = ReviewRepository()
        repository.diffs = [Self.binary("logo.png", .modified)]
        // The fake git names the fork point from main `base-main`.
        repository.commitFiles["base-main:logo.png"] = Self.old
        repository.fileBytes["logo.png"] = Self.new
        let selection = try #require(await shown("logo.png", in: repository, copy: .workspace))
        #expect(selection.pictures?.before == .bytes(Data(Self.old.utf8)))
        #expect(selection.pictures?.after == .bytes(Self.new))
    }

    @Test("A renamed PDF is read at its old path before the change")
    func renamedPDF() async throws {
        var repository = ReviewRepository()
        repository.diffs = [Self.binary("docs/guide.pdf", .renamed, oldPath: "guide.pdf")]
        repository.commitFiles["HEAD:guide.pdf"] = Self.old
        repository.fileBytes["guide.pdf"] = Self.new
        let pictures = try #require(await shown("docs/guide.pdf", in: repository)?.pictures)
        #expect(pictures.kind == .pdf)
        #expect(pictures.before == .bytes(Data(Self.old.utf8)))
    }

    @Test("A new image has only the version after, a deleted one only the version before")
    func addedAndDeleted() async throws {
        var repository = ReviewRepository()
        repository.diffs = [Self.binary("gone.png", .deleted)]
        repository.untracked = ["new.png"]
        repository.commitFiles["HEAD:gone.png"] = Self.old
        repository.fileBytes["new.png"] = Self.new
        let added = try #require(await shown("new.png", in: repository)?.pictures)
        #expect(added.before == nil)
        #expect(added.after == .bytes(Self.new))
        let deleted = try #require(await shown("gone.png", in: repository)?.pictures)
        #expect(deleted.before == .bytes(Data(Self.old.utf8)))
        #expect(deleted.after == nil)
    }

    @Test("A commit's image is read at the commit and at its first parent")
    func commitImage() async throws {
        let hash = "a41c9e2f00"
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py")]
        repository.commitDiffs[hash] = [Self.binary("logo.png", .modified)]
        repository.commitFiles["\(hash)^:logo.png"] = Self.old
        repository.commitFiles["\(hash):logo.png"] = "committed\u{0}"
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        review.review(project.main)
        _ = await eventually { !review.isLoading && review.selection != nil }
        review.review(project.main, commit: commit(hash, "new logo"), file: "logo.png")
        #expect(await eventually { review.selection?.commit == hash && review.selection?.file.path == "logo.png" })
        #expect(review.selection?.pictures?.before == .bytes(Data(Self.old.utf8)))
        #expect(review.selection?.pictures?.after == .bytes(Data("committed\u{0}".utf8)))
    }

    @Test("An image larger than the viewer reads is measured on disk, not read")
    func tooLargeOnDisk() async throws {
        var repository = ReviewRepository()
        repository.diffs = [Self.binary("huge.png", .modified)]
        repository.commitFiles["HEAD:huge.png"] = Self.old
        repository.fileSizes["huge.png"] = PictureKind.largestRead + 1
        let selection = try #require(await shown("huge.png", in: repository))
        #expect(selection.pictures?.after == .tooLarge(bytes: PictureKind.largestRead + 1))
        #expect(selection.pictures?.before == .bytes(Data(Self.old.utf8)))
    }

    @Test("A binary that is no picture and an SVG with lines show no pictures")
    func notPictures() async throws {
        var repository = ReviewRepository()
        repository.diffs = [Self.binary("app.zip", .modified), modifiedDiff("icon.svg")]
        #expect(try #require(await shown("app.zip", in: repository)).pictures == nil)
        #expect(try #require(await shown("icon.svg", in: repository)).pictures == nil)
    }

    @Test("Which versions a change has")
    func versions() {
        #expect(ReviewPictures.versions(of: .added) == (false, true))
        #expect(ReviewPictures.versions(of: .untracked) == (false, true))
        #expect(ReviewPictures.versions(of: .deleted) == (true, false))
        for kind in [FileChangeKind.modified, .renamed, .copied, .conflicted] {
            #expect(ReviewPictures.versions(of: kind) == (true, true))
        }
    }
}
