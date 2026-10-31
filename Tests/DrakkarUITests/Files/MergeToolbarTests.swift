import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Compare with disk: the bar's counter and arrows")
struct MergeToolbarTests {
    @Test("Some still to choose: the count of all and of the waiting ones, by a yellow dot")
    func toChoose() {
        let counter = MergeToolbar.counter(choices: [nil, .theirs, nil, .mine])
        #expect(counter == MergeToolbar.Counter(text: "4 differences · 2 to choose", dot: .waiting))
    }

    @Test("Every difference chosen: all chosen, by a green dot")
    func allChosen() {
        let counter = MergeToolbar.counter(choices: [.mine, .theirs, .theirs])
        #expect(counter == MergeToolbar.Counter(text: "3 differences · all chosen", dot: .done))
    }

    @Test("One difference is singular")
    func one() {
        #expect(MergeToolbar.counter(choices: [nil]).text == "1 difference · 1 to choose")
        #expect(MergeToolbar.counter(choices: [.mine]).text == "1 difference · all chosen")
    }

    @Test("No differences, the buffer matching the disk: nothing to choose, by a green dot")
    func none() {
        let counter = MergeToolbar.counter(choices: [])
        #expect(counter == MergeToolbar.Counter(text: "0 differences · all chosen", dot: .done))
    }

    @Test("The arrows and Apply follow what is left: arrows off and Apply on once every side is chosen")
    func arrowsWithoutOpen() throws {
        let base = (0..<20).map { "line \($0)" }
        var mine = base
        var disk = base
        for line in [4, 12] {
            mine[line] = "mine \(line)"
            disk[line] = "agent \(line)"
        }
        var session = FilesStore.mergeSession(
            base: base.joined(separator: "\n"),
            mine: mine.joined(separator: "\n"),
            disk: disk.joined(separator: "\n"),
            agent: .claude
        )
        #expect(session.choices == [nil, nil])
        let bar = MergeToolbar()
        let arrows = bar.subviews.compactMap { $0 as? PathButton }
        try #require(arrows.count == 2)
        let apply = try #require(bar.subviews.compactMap { $0 as? ChromeButton }.first { $0.title == "Apply" })

        session.choices = [.mine, nil]
        bar.show(session, conflict: nil)
        #expect(arrows.map(\.isEnabled) == [true, true])
        #expect(!apply.isEnabled)
        #expect(apply.toolTip == "Choose a side for every difference first")

        session.choices = [.mine, .theirs]
        bar.show(session, conflict: nil)
        #expect(arrows.map(\.isEnabled) == [false, false])
        #expect(apply.isEnabled)
        #expect(apply.toolTip == "Apply (⌘S)")
    }
}
