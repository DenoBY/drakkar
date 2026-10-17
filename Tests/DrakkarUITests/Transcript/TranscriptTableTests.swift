import Testing

@testable import DrakkarUI

@Suite("Transcript table columns")
struct TranscriptTableTests {
    private func widths(_ natural: [Int], minimum: [Int]? = nil, available: Int) -> [Int] {
        TranscriptTable.columnWidths(natural: natural, minimum: minimum ?? natural, available: available)
    }

    @Test("A table that fits keeps the natural width of its columns")
    func fits() {
        #expect(widths([3, 5], available: 20) == [3, 5])
        #expect(widths([3, 5], available: 8) == [3, 5])
    }

    @Test("A short column keeps its width and a long one takes the rest")
    func longText() {
        #expect(widths([8, 100], minimum: [8, 12], available: 60) == [8, 52])
        #expect(widths([20, 100], minimum: [5, 9], available: 60) == [20, 40])
    }

    @Test("Long columns split what the short ones leave evenly")
    func shortColumns() {
        #expect(widths([4, 80, 6, 50], minimum: [4, 10, 6, 10], available: 70) == [4, 30, 6, 30])
        #expect(widths([50, 50, 50], minimum: [5, 5, 5], available: 100) == [34, 33, 33])
    }

    @Test("No column goes below its longest word")
    func minimum() {
        #expect(widths([100, 100, 3], minimum: [24, 5, 3], available: 40) == [24, 13, 3])
    }

    @Test("Too many columns keep their longest word and overflow")
    func manyColumns() {
        let natural = Array(repeating: 10, count: 8)
        let minimum = Array(repeating: 8, count: 8)
        #expect(widths(natural, minimum: minimum, available: 40) == minimum)
        #expect(widths(natural, minimum: minimum, available: -3) == minimum)
    }

    @Test("An empty column takes no width")
    func emptyColumn() {
        #expect(widths([0, 30], minimum: [0, 5], available: 10) == [0, 10])
    }

    @Test("Cells are measured in columns of text, Cyrillic included, and kept apart by separators")
    func measure() {
        let rows: [[[TranscriptRun]]] = [
            [
                [TranscriptRun(text: "Ключ", ink: .primary)],
                [TranscriptRun(text: "Значение по умолчанию", ink: .primary)],
            ],
            [[], [TranscriptRun(text: "да", ink: .terminal)]],
        ]
        let (runs, table) = TranscriptTable.make(rows: rows, separatorInk: .faint)
        let text = runs.map(\.text).joined()
        #expect(text == "Ключ\nЗначение по умолчанию\n\nда")
        #expect(table.cells == [[0..<4, 5..<26], [27..<27, 28..<30]])
        #expect(table.natural == [4, 21])
        #expect(table.longestWord == [4, 9])
        #expect(table.chrome == 7)
    }

    @Test("A tab in a cell is measured and indexed as the four spaces the line draws")
    func tabInCell() {
        let rows: [[[TranscriptRun]]] = [
            [[TranscriptRun(text: "a\tb", ink: .primary)], [TranscriptRun(text: "c", ink: .primary)]]
        ]
        let (runs, table) = TranscriptTable.make(rows: rows, separatorInk: .faint)
        let line = TranscriptLine(runs, level: 0, table: table)
        #expect(line.text == "a    b\nc")
        let cells = table.cells[0].map { range in
            let utf16 = Array(line.text.utf16)
            return String(decoding: utf16[range], as: UTF16.self)
        }
        #expect(cells == ["a    b", "c"])
        #expect(table.natural == [6, 1])
    }

    @Test("Rules and borders are drawn for the column widths")
    func boxLines() {
        #expect(TranscriptTable.rule(.top, widths: [1, 2]) == "┌───┬────┐")
        #expect(TranscriptTable.rule(.middle, widths: [1, 2]) == "├───┼────┤")
        #expect(TranscriptTable.rule(.bottom, widths: [1, 2]) == "└───┴────┘")
        #expect(TranscriptTable.borders(widths: [1, 2]) == "│   │    │")
        #expect(TranscriptTable.cellColumns(widths: [1, 2]) == [2, 6])
    }
}
