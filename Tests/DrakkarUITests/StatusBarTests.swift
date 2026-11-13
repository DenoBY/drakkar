import AppKit
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Status bar")
struct StatusBarTests {
    private let root = URL(filePath: "/Users/someone/Projects/drakkar", directoryHint: .isDirectory)

    @Test("A copy inside the project folder is named from the project")
    func insideProject() {
        let path = root.appending(path: ".worktrees/ws-3", directoryHint: .isDirectory)
        #expect(StatusBarView.locationPath(of: path, root: root, name: "drakkar") == "drakkar/.worktrees/ws-3")
        #expect(StatusBarView.locationPath(of: root, root: root, name: "drakkar") == "drakkar")
    }

    @Test("This Mac's main checkout has no location, its folder is the project's tab; any other copy has one")
    func mainCheckoutUnnamed() {
        #expect(!StatusBarView.showsLocation(isMain: true, isRetired: false, onServer: false))
        #expect(StatusBarView.showsLocation(isMain: false, isRetired: false, onServer: false))
        #expect(StatusBarView.showsLocation(isMain: true, isRetired: true, onServer: false))
        #expect(StatusBarView.showsLocation(isMain: true, isRetired: false, onServer: true))
    }

    @Test("A copy outside the project folder shows its path from the home folder")
    func outsideProject() {
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
        let path = home.appending(path: ".drakkar/worktrees/drakkar-1a2b3c4d/ws-3", directoryHint: .isDirectory)
        let shown = StatusBarView.locationPath(of: path, root: root, name: "drakkar")
        #expect(shown == "~/.drakkar/worktrees/drakkar-1a2b3c4d/ws-3")
    }

    @Test("A folder that only starts like the project's is not inside it")
    func siblingFolder() {
        let path = URL(filePath: "/Users/someone/Projects/drakkar2", directoryHint: .isDirectory)
        #expect(StatusBarView.locationPath(of: path, root: root, name: "drakkar") == "/Users/someone/Projects/drakkar2")
    }

    @Test("A long path is cut in the middle and keeps the copy's folder")
    func cutInTheMiddle() {
        let shown = StatusBarFit.shown("~/.drakkar/worktrees/drakkar-1a2b3c4d/ws-3", width: 25) { CGFloat($0.count) }
        #expect(shown == "~/…/drakkar-1a2b3c4d/ws-3")
    }

    @Test("A path outside the home folder keeps its leading slash when it is cut")
    func cutKeepsRoot() {
        let forms = StatusBarFit.shortenings(of: "/Volumes/ssd/wt/ws-3")
        #expect(forms == ["/Volumes/…/wt/ws-3", "/Volumes/…/ws-3", "ws-3"])
    }

    @Test("A workspace of several repositories shows its branch and its projects, not a Merge target")
    func groupBranch() {
        let shown = StatusBarView.groupBranch("feature/payments-v2", projects: ["api", "web", "docs"])
        #expect(shown == "feature/payments-v2 · api, web, docs")
        #expect(StatusBarView.groupBranch("feature/payments-v2", projects: []) == "feature/payments-v2")
    }
}
