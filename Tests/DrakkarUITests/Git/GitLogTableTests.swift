import AppKit
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Git log rows: subject indent and ref chips")
struct GitLogTableTests {
    /// Six points a character, like a monospaced name.
    private let mono: (String) -> CGFloat = { CGFloat($0.count) * 6 }

    private func commit(_ hash: String, subject: String, refs: [Ref] = []) -> Commit {
        Commit(hash: hash, parents: [], author: "Novak.J", email: "", date: Date(), subject: subject, refs: refs)
    }

    @Test("A narrow table keeps the chip, flush against the author column, and cuts the long subject before it")
    func chipNextToAuthor() throws {
        let table = GitLogTable()
        let long = String(repeating: "reattach after an ssh drop with a backoff ", count: 8)
        let commits = [commit("a", subject: long, refs: [Ref(name: "fix/ssh-reattach", kind: .local)])]
        table.show(commits: commits, graph: CommitGraph.layout(commits), remotes: ["origin"], selected: nil)
        #expect(table.frame.width == LogTableMetrics.minimumWidth)
        typealias Dims = LogTableMetrics
        let authorX = Dims.minimumWidth - Dims.rightPadding - Dims.dateWidth - Dims.columnGap - Dims.authorWidth
        let layout = table.rowLayout(0)
        let chip = try #require(layout.chips.first)
        #expect(chip.text == "fix/ssh-reattach")
        #expect(chip.x + chip.width == authorX - Dims.columnGap)
        #expect(layout.subject.upperBound == chip.x - Dims.chipGap)
        #expect(layout.subject.upperBound - layout.subject.lowerBound >= Dims.subjectMinimum)
    }

    @Test("Each row's subject starts right after its own rightmost lane, passing lines included")
    func indentPerRow() {
        let table = GitLogTable()
        let commits = (0..<5).map { commit("\($0)", subject: "subject \($0)") }
        let passing = (1...4).map { GraphLine(kind: .through, lane: $0, color: $0) }
        let graph = [
            GraphRow(lane: 0, color: 0, width: 1, lines: []),
            GraphRow(lane: 4, color: 4, width: 5, lines: []),
            GraphRow(lane: 0, color: 0, width: 5, lines: passing),
            GraphRow(lane: 0, color: 0, width: 20, lines: []),
        ]
        table.show(commits: commits, graph: graph, remotes: [], selected: nil)
        let starts = commits.indices.map { table.rowLayout($0).subject.lowerBound }
        // 4 padding + lane 8 + 14 a lane + node 4 + 10 gap; past the graph's limit lanes are clipped;
        // a row without a graph draws a dot on lane 0.
        #expect(starts == [26, 82, 82, 174, 26])
    }

    @Test("Long names drop path segments from the left, then cut the end, down to the least width")
    func forms() {
        let remote = RefChip(name: "origin/release/2026-10-hotfix", kind: .remote).forms(measure: mono)
        #expect(
            Array(remote.texts.prefix(4)) == [
                "origin/release/2026-10-hotfix", "../release/2026-10-hotfix", "../2026-10-hotfix", "../2026-10-hotfi…",
            ]
        )
        #expect(remote.texts.last == "../2…")
        #expect(remote.widths.first == LogTableMetrics.chipIcon + LogTableMetrics.chipIconGap + 29 * 6)
        #expect(RefChip(name: "main", kind: .local).forms(measure: mono).texts == ["main"])
    }

    @Test("The widest chip shortens first, one step at a time, and short chips stay whole")
    func shorteningOrder() {
        let first = RefChip(name: "aaaa/bbbbbbbbbbbbbbbbbbbb", kind: .local).forms(measure: mono)
        let second = RefChip(name: "cccccccccccccccccccc", kind: .local).forms(measure: mono)
        // The chips take 310, five more than the room leaves beside an 80-point subject.
        let room = LogTableMetrics.subjectMinimum + LogTableMetrics.chipGap + 305
        let layout = LogRowLayout.fit(subjectWidth: 500, chips: [first, second], from: 0, to: room)
        #expect(layout.chips.map(\.text) == ["../bbbbbbbbbbbbbbbbbbbb", "cccccccccccccccccccc"])

        let main = RefChip(name: "main", kind: .local).forms(measure: mono)
        let twin = RefChip(name: "feature/PP-113-new-checkout-flow-for-guest-users", kind: .twin).forms(measure: mono)
        let narrow = LogRowLayout.fit(subjectWidth: 500, chips: [main, twin], from: 0, to: 250)
        #expect(narrow.chips.first?.text == "main")
        #expect(narrow.chips.last?.text.hasPrefix("../PP-113-new") == true)
        #expect(narrow.chips.last?.text.hasSuffix("…") == true)
        #expect(narrow.subject.upperBound >= LogTableMetrics.subjectMinimum)
        #expect(narrow.chips.last.map { $0.x + $0.width } == 250)
    }

    @Test("Chips at their shortest stay and the subject is cut further; a chip with no room at all is left out")
    func shortestChips() {
        let twin = RefChip(name: "feature/PP-113-new-checkout-flow", kind: .twin).forms(measure: mono)
        let tight = LogRowLayout.fit(subjectWidth: 500, chips: [twin], from: 0, to: 100)
        #expect(tight.chips.map(\.text) == ["../P…"])
        #expect(tight.subject == 0..<40)

        let none = LogRowLayout.fit(subjectWidth: 500, chips: [twin], from: 0, to: 40)
        #expect(none.chips.isEmpty)
        #expect(none.subject == 0..<40)

        let short = LogRowLayout.fit(subjectWidth: 60, chips: [], from: 26, to: 396)
        #expect(short.subject == 26..<86)
    }

    private func commit(_ hash: String, _ parents: [String], head: Bool = false) -> Commit {
        Commit(
            hash: hash,
            parents: parents,
            author: "Novak.J",
            email: "",
            date: Date(),
            subject: hash,
            refs: head ? [Ref(name: "main", kind: .head)] : []
        )
    }

    @Test("A lane the merge's parent joins from the right comes down both straight and from the merge's dot")
    func joinFromRight() {
        let rows = CommitGraph.layout([
            commit("M", ["A", "B"], head: true),
            commit("B", ["C", "A"]),
            commit("A", ["R"]),
            commit("C", ["R"]),
            commit("R", []),
        ])
        #expect(GitLogTable.origins(of: 0, under: rows[1]) == [0, 1])
        #expect(GitLogTable.origins(of: 1, under: rows[1]) == [1])
        #expect(GitLogTable.origins(of: 0, under: rows[0]) == [0])
        #expect(GitLogTable.origins(of: 1, under: rows[0]) == [0])
    }

    @Test("A lane the merge's parent joins from the left comes down both straight and from the merge's dot")
    func joinFromLeft() {
        let rows = CommitGraph.layout([
            commit("X", ["B"]),
            commit("M", ["A", "B"], head: true),
            commit("A", ["B"]),
            commit("B", []),
        ])
        #expect(GitLogTable.origins(of: 1, under: rows[1]) == [1, 0])
        #expect(GitLogTable.origins(of: 0, under: rows[1]) == [0])
    }
}
