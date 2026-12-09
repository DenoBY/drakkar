import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Changed images and PDFs in the tab of a file of a commit")
struct CommitFilePicturesTests {
    private static let hash = "a41c9e2f00"
    private static let old = "old\u{0}png"
    private static let new = "new\u{0}png"

    private static func binary(_ path: String, _ kind: FileChangeKind, oldPath: String? = nil) -> FileDiff {
        FileDiff(change: FileChange(path: path, oldPath: oldPath, kind: kind), hunks: [], isBinary: true)
    }

    private func shown(_ diff: FileDiff, files: [String: String], parent: String? = nil) async throws
        -> CommitFileDiff.Shown
    {
        var repository = ReviewRepository()
        repository.commits = [commit(Self.hash, "new logo")]
        repository.commitDiffs[Self.hash] = [diff]
        repository.commitFiles = files
        let (project, _) = await ReviewHarness(repository).open()
        let file = CommitFileTab(commit: commit(Self.hash, "new logo"), path: diff.change.path, parent: parent)
        let model = CommitFileDiff(file, project: project)
        model.load()
        _ = await eventually { model.phase != .loading }
        guard case .shown(let shown) = model.phase else {
            Issue.record("expected the diff, got \(model.phase)")
            throw CancellationError()
        }
        return shown
    }

    @Test("A modified image is read at the commit's first parent and at the commit")
    func modified() async throws {
        let shown = try await shown(
            Self.binary("assets/logo.png", .modified),
            files: ["\(Self.hash)^:assets/logo.png": Self.old, "\(Self.hash):assets/logo.png": Self.new]
        )
        let pictures = try #require(shown.pictures)
        #expect(pictures.kind == .raster)
        #expect(pictures.before == .bytes(Data(Self.old.utf8)))
        #expect(pictures.after == .bytes(Data(Self.new.utf8)))
    }

    @Test("A merge's file against another parent is read at that parent before")
    func otherParent() async throws {
        let shown = try await shown(
            Self.binary("logo.png", .modified),
            files: ["p2:logo.png": Self.old, "\(Self.hash):logo.png": Self.new],
            parent: "p2"
        )
        #expect(shown.pictures?.before == .bytes(Data(Self.old.utf8)))
    }

    @Test("An added image has only the version after, a deleted one only the version before")
    func addedAndDeleted() async throws {
        let added = try await shown(Self.binary("new.png", .added), files: ["\(Self.hash):new.png": Self.new])
        #expect(added.pictures?.before == nil)
        #expect(added.pictures?.after == .bytes(Data(Self.new.utf8)))
        let deleted = try await shown(Self.binary("gone.png", .deleted), files: ["\(Self.hash)^:gone.png": Self.old])
        #expect(deleted.pictures?.before == .bytes(Data(Self.old.utf8)))
        #expect(deleted.pictures?.after == nil)
    }

    @Test("A renamed PDF is read at its old path before the commit")
    func renamedPDF() async throws {
        let shown = try await shown(
            Self.binary("docs/guide.pdf", .renamed, oldPath: "guide.pdf"),
            files: ["\(Self.hash)^:guide.pdf": Self.old, "\(Self.hash):docs/guide.pdf": Self.new]
        )
        let pictures = try #require(shown.pictures)
        #expect(pictures.kind == .pdf)
        #expect(pictures.before == .bytes(Data(Self.old.utf8)))
        #expect(pictures.after == .bytes(Data(Self.new.utf8)))
    }

    @Test("An image larger than the viewer reads is too large, its size unknown")
    func tooLarge() async throws {
        let huge = String(repeating: "x", count: PictureKind.largestRead + 1)
        let shown = try await shown(
            Self.binary("huge.png", .modified),
            files: ["\(Self.hash)^:huge.png": Self.old, "\(Self.hash):huge.png": huge]
        )
        #expect(shown.pictures?.after == .tooLarge(bytes: nil))
        #expect(shown.pictures?.before == .bytes(Data(Self.old.utf8)))
    }

    @Test("A binary that is no picture and a text file show no pictures")
    func notPictures() async throws {
        #expect(try await shown(Self.binary("app.zip", .modified), files: [:]).pictures == nil)
        #expect(try await shown(modifiedDiff("icon.svg"), files: [:]).pictures == nil)
    }
}
