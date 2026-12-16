import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Pane names in the pane menus")
struct PaneNamesTests {
    private let root = URL(filePath: "/Users/someone/Projects/drakkar", directoryHint: .isDirectory)

    @Test("A shell is named by the last folder of its header's path")
    func folder() {
        let tests = root.appending(path: ".worktrees/fix-reattach/tests", directoryHint: .isDirectory)
        #expect(PaneNames.folder(of: tests, root: root, name: "drakkar", home: nil) == "tests")
        #expect(PaneNames.folder(of: root, root: root, name: "drakkar", home: nil) == "drakkar")
        let outside = URL(filePath: "/Volumes/ssd/wt/ws-3", directoryHint: .isDirectory)
        #expect(PaneNames.folder(of: outside, root: root, name: "drakkar", home: nil) == "ws-3")
    }

    @Test("Shells in one folder go by their titles; a lone folder name stays")
    func distinct() {
        let names = PaneNames.distinct([
            ("claude", nil), ("swift", "swift build"), ("tests", "pytest -q"), ("swift", " "), ("docs", "vim"),
        ])
        #expect(names == ["claude", "swift build", "tests", "swift", "docs"])
    }
}
