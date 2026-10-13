import DrakkarCore
import Testing

@testable import DrakkarState

@Suite("Diff line cursor")
struct DiffNavigationTests {
    /// A fold, three lines, a hunk header, two lines.
    private let stops: [DiffStop] = [.fold, .line, .line, .line, .pass, .line, .line]

    @Test("↑ ↓ step over rows the cursor passes and stop at both ends; a fold is a stop")
    func arrows() {
        #expect(DiffNavigation.step(.down, from: 3, in: stops) == 5)
        #expect(DiffNavigation.step(.up, from: 5, in: stops) == 3)
        #expect(DiffNavigation.step(.up, from: 1, in: stops) == 0)
        #expect(DiffNavigation.step(.up, from: 0, in: stops) == nil)
        #expect(DiffNavigation.step(.down, from: 6, in: stops) == nil)
    }

    @Test("Home and End go to the first and last stop; without a cursor ↓ starts at the top, ↑ at the bottom")
    func edges() {
        #expect(DiffNavigation.step(.first, from: 5, in: stops) == 0)
        #expect(DiffNavigation.step(.last, from: 1, in: stops) == 6)
        #expect(DiffNavigation.step(.last, from: 6, in: stops) == nil)
        #expect(DiffNavigation.step(.down, from: nil, in: stops) == 0)
        #expect(DiffNavigation.step(.up, from: nil, in: stops) == 6)
        #expect(DiffNavigation.step(.down, from: nil, in: []) == nil)
    }

    @Test("] and [ go to the next change below the cursor and the start of the change above")
    func changes() {
        let starts = [3, 10, 20]
        #expect(DiffNavigation.change(from: 3, starts: starts, forward: true) == 10)
        #expect(DiffNavigation.change(from: 12, starts: starts, forward: false) == 10)
        #expect(DiffNavigation.change(from: 10, starts: starts, forward: false) == 3)
        #expect(DiffNavigation.change(from: 20, starts: starts, forward: true) == nil)
        #expect(DiffNavigation.change(from: 2, starts: starts, forward: false) == nil)
    }

    @Test("} and { go round the notes of the file")
    func notes() {
        let notes = [12, 4, 30]
        #expect(DiffNavigation.note(from: 5, notes: notes, forward: true) == 12)
        #expect(DiffNavigation.note(from: 30, notes: notes, forward: true) == 4)
        #expect(DiffNavigation.note(from: 4, notes: notes, forward: false) == 30)
        #expect(DiffNavigation.note(from: nil, notes: notes, forward: false) == 30)
        #expect(DiffNavigation.note(from: 7, notes: [7], forward: true) == nil)
        #expect(DiffNavigation.note(from: 7, notes: [], forward: true) == nil)
    }

    @Test("A pick runs either way between its ends and leaves folds and headers out")
    func picked() {
        #expect(DiffNavigation.picked(from: 6, to: 0, in: stops) == [1, 2, 3, 5, 6])
        #expect(DiffNavigation.picked(from: 2, to: 2, in: stops) == [2])
    }
}
