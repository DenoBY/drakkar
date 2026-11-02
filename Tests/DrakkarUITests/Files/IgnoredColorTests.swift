import AppKit
import Foundation
import Testing

@testable import DrakkarCore
@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("What git ignores is drawn in the ignored colour")
struct IgnoredColorTests {
    private func treeNameColor(
        _ id: String,
        folder: Bool = false,
        mark: GitMark? = nil,
        excluded: Bool = false
    ) -> NSColor? {
        var row = FileTreeRow(
            id: id,
            name: (id as NSString).lastPathComponent,
            depth: 0,
            isFolder: folder,
            isExpanded: false,
            mark: mark
        )
        row.isExcluded = excluded
        let cell = TreeCell()
        cell.show(row, isActive: false, highlight: nil, menuOpen: false)
        let name = cell.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == row.name }
        return name?.textColor
    }

    private func color(of text: NSAttributedString) -> NSColor? {
        text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    private func hit(isIgnored: Bool) -> SearchHit {
        SearchHit(
            path: "logs/app.log",
            line: 1,
            text: "started",
            range: NSRange(location: 0, length: 7),
            isIgnored: isIgnored
        )
    }

    private func candidate(mark: GitMark?) -> QuickOpenCandidate {
        QuickOpenCandidate(copy: URL(filePath: "/repo"), copyName: "repo", path: "logs/app.log", mark: mark)
    }

    @Test("In the tree: a file and a folder git ignores, and an excluded folder without git")
    func treeIgnored() {
        let ignored = Theme.Color.ignored.nsColor
        #expect(treeNameColor(".env", mark: .ignored) == ignored)
        #expect(treeNameColor("logs/", folder: true, mark: .ignored) == ignored)
        #expect(treeNameColor("node_modules/", folder: true, excluded: true) == ignored)
    }

    @Test("In an excluded folder a file new to git stays ignored; a modified one shows its change")
    func treeExcluded() {
        #expect(treeNameColor(".idea/new.xml", mark: .untracked, excluded: true) == Theme.Color.ignored.nsColor)
        #expect(treeNameColor(".idea/a.xml", mark: .modified, excluded: true) == Theme.Color.statusWorking.nsColor)
    }

    @Test("An ordinary row keeps the body colour")
    func treeOrdinary() {
        #expect(treeNameColor("README.md") == Theme.Color.textBody.nsColor)
    }

    @Test("Find in files: the name of an ignored file, selected or not; others as before", arguments: [true, false])
    func findFileName(isSelected: Bool) {
        #expect(color(of: HitList.file(hit(isIgnored: true), isSelected: isSelected)) == Theme.Color.ignored.nsColor)
        let plain = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        #expect(color(of: HitList.file(hit(isIgnored: false), isSelected: isSelected)) == plain.nsColor)
    }

    @Test("Open file: the name of an ignored file, selected or not; others as before", arguments: [true, false])
    func openFileName(isSelected: Bool) {
        let ignored = QuickList.name(candidate(mark: .ignored), matches: [], isSelected: isSelected)
        #expect(color(of: ignored) == Theme.Color.ignored.nsColor)
        let plain = QuickList.name(candidate(mark: nil), matches: [], isSelected: isSelected)
        #expect(color(of: plain) == (isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).nsColor)
    }
}
