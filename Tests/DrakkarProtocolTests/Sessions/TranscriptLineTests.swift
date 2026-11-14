import DrakkarModel
import Testing

@testable import DrakkarProtocol

@Suite struct TranscriptLineTests {
    private let items = (0..<10).map { TranscriptItem.answer(markdown: String(repeating: "\($0)", count: 100)) }

    @Test func aLongChangeGoesInPartsThatTogetherMakeIt() throws {
        let previous = Array(items.prefix(2))
        let lines = TranscriptLine.lines(from: previous, to: items, partBytes: 250)
        #expect(lines.count > 2)
        #expect(lines.dropLast().allSatisfy { !$0.isWhole })
        #expect(lines.last?.isWhole == true)
        var built = previous
        for line in lines { built = try #require(line.applied(to: built)) }
        #expect(built == items)
    }

    @Test func aShortChangeIsOneLineOfWhatChanged() {
        #expect(TranscriptLine.lines(from: items, to: items) == [.items(kept: 10, items: [])])
        let grown = items + [.answer(markdown: "more")]
        #expect(TranscriptLine.lines(from: items, to: grown) == [.items(kept: 10, items: [.answer(markdown: "more")])])
    }

    @Test func aLineThatKeepsMoreThanThereIsDoesNotApply() {
        #expect(TranscriptLine.items(kept: 3, items: []).applied(to: Array(items.prefix(2))) == nil)
        #expect(TranscriptLine.failed(.emptyTitle).applied(to: []) == nil)
    }
}
