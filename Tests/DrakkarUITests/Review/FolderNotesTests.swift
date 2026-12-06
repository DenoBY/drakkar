import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Notes on a folder row of CHANGED FILES")
struct FolderNotesTests {
    private let row = ReviewTreeRow.folder(path: "bookmarks", name: "bookmarks", depth: 0, fileCount: 2)

    @Test func anOpenFolderLeavesItsNotesToItsFiles() {
        #expect(TreeRowLook.folder(row, count: 2, notes: 3, open: true).notes == nil)
    }

    @Test func aClosedFolderCountsTheNotesOfTheFilesItHides() {
        #expect(TreeRowLook.folder(row, count: 2, notes: 3, open: false).notes?.plain == "● 3")
    }
}
