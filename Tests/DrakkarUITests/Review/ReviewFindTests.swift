import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Find in Review")
struct ReviewFindTests {
    @Test("↵ and ⇧↵ go round past either end; without a current match they start at the first or the last")
    func stepWraps() {
        #expect(FindBar.step(from: 0, count: 3, backwards: false) == 1)
        #expect(FindBar.step(from: 2, count: 3, backwards: false) == 0)
        #expect(FindBar.step(from: 0, count: 3, backwards: true) == 2)
        #expect(FindBar.step(from: nil, count: 3, backwards: false) == 0)
        #expect(FindBar.step(from: nil, count: 3, backwards: true) == 2)
        #expect(FindBar.step(from: 0, count: 1, backwards: true) == 0)
        #expect(FindBar.step(from: nil, count: 0, backwards: false) == nil)
    }

    @Test("The current match is the first at or after the place looked from, round to the first; none for no place")
    func currentFromPlace() {
        let matches = [
            DiffTextMatch(line: .new(3), range: 4..<7),
            DiffTextMatch(line: .old(8), range: 0..<3),
            DiffTextMatch(line: .new(8), range: 2..<5),
            DiffTextMatch(line: .new(8), range: 9..<12),
        ]
        let rows: [DiffLineID: Int] = [.new(3): 1, .old(8): 5, .new(8): 6]
        #expect(ReviewFind.current(in: matches, row: { rows[$0] }, from: nil) == 0)
        #expect(ReviewFind.current(in: matches, row: { rows[$0] }, from: (row: 1, column: 4)) == 0)
        #expect(ReviewFind.current(in: matches, row: { rows[$0] }, from: (row: 1, column: 5)) == 1)
        #expect(ReviewFind.current(in: matches, row: { rows[$0] }, from: (row: 6, column: 3)) == 3)
        #expect(ReviewFind.current(in: matches, row: { rows[$0] }, from: (row: 6, column: 10)) == 0)
        #expect(ReviewFind.current(in: [], row: { rows[$0] }, from: (row: 0, column: 0)) == nil)
    }
}
