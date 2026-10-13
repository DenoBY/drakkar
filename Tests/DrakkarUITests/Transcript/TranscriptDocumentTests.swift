import DrakkarCore
import Foundation
import Testing

@testable import DrakkarUI

@Suite("Transcript document")
struct TranscriptDocumentTests {
    private func makeDocument(_ items: [TranscriptItem]) -> TranscriptDocument {
        let document = TranscriptDocument(builder: TranscriptBlockBuilder())
        document.geometry = TranscriptStyle().geometry(width: 800)
        document.update(items)
        return document
    }

    private let longOutput = (1...10).map { "out \($0)" }.joined(separator: "\n")

    private var items: [TranscriptItem] {
        [
            .answer(markdown: "before any prompt"),
            .prompt(text: "first", date: nil),
            .toolCall(ToolCall(id: "1", name: "Bash", argument: "make", output: longOutput, state: .succeeded)),
            .prompt(text: "second", date: nil),
            .answer(markdown: "the end"),
        ]
    }

    @Test("Blocks stack without overlap and prompts are indexed")
    func offsets() {
        let document = makeDocument(items)
        #expect(document.prompts == [1, 3])
        for index in 1..<document.blocks.count {
            #expect(document.tops[index] == document.tops[index - 1] + document.blocks[index - 1].layout.height)
        }
        #expect(document.block(at: document.tops[2] + 1) == 2)
        #expect(document.block(at: -5) == 0)
        #expect(document.prompt(containing: 0) == nil)
        #expect(document.prompt(containing: 2) == 0)
        #expect(document.prompt(containing: 4) == 1)
    }

    @Test("Unfolding a block grows it and moves only the blocks below")
    func unfold() {
        let document = makeDocument(items)
        let before = document.tops
        document.setExpanded(true, block: 2)
        #expect(document.tops[...2] == before[...2])
        #expect(document.tops[3] > before[3])
        #expect(document.isAllExpanded)
        document.setAllExpanded(false)
        #expect(document.tops == before)
    }

    @Test("A live update keeps folds of unchanged blocks and of a block that grew")
    func liveUpdate() {
        var items = items
        let document = makeDocument(items)
        document.setExpanded(true, block: 2)
        items[2] = .toolCall(
            ToolCall(id: "1", name: "Bash", argument: "make", output: longOutput + "\nmore", state: .succeeded)
        )
        items.append(.answer(markdown: "new"))
        #expect(document.update(items) == 2)
        #expect(document.blocks.count == 6)
        #expect(document.blocks[2].isExpanded)
        #expect(document.update(items) == nil)
    }

    @Test("Search finds matches in folded output too and counts them per prompt")
    func search() {
        let document = makeDocument(items)
        document.search("OUT")
        #expect(document.matches.count == 10)
        #expect(document.matchesPerPrompt == [10, 0])
        document.search("e")
        #expect(document.matchesPerPrompt.reduce(0, +) < document.matches.count)
        document.search("")
        #expect(document.matches.isEmpty)
    }

    @Test("Revealing a match in folded output unfolds its block and gives its row")
    func reveal() throws {
        let document = makeDocument(items)
        document.search("out 9")
        let match = try #require(document.matches.first)
        #expect(!document.blocks[match.block].isExpanded)
        document.reveal(match)
        #expect(document.blocks[match.block].isExpanded)
        let y = try #require(document.y(of: match))
        #expect(y > document.tops[match.block])
    }

    @Test("Search off the main actor finds the same; matches of older lines or a cancelled search are dropped")
    func searchOffMain() async {
        let document = makeDocument(items)
        let lines = document.searchLines
        let generation = document.linesGeneration
        let found = await TranscriptDocument.find("OUT", in: lines)
        #expect(found.count == 10)
        document.update(items + [.answer(markdown: "out again")])
        document.setMatches(found, for: "OUT", generation: generation)
        #expect(document.matches.isEmpty)
        let fresh = await TranscriptDocument.find("OUT", in: document.searchLines)
        document.setMatches(fresh, for: "OUT", generation: document.linesGeneration)
        #expect(document.matches.count == 11)
        let cancelled = Task.detached { await TranscriptDocument.find("OUT", in: lines) }
        cancelled.cancel()
        #expect(await cancelled.value.isEmpty)
    }

    @Test("New lines keep the matches of the blocks before them until the search runs again")
    func updateKeepsEarlierMatches() {
        let document = makeDocument(items)
        document.search("e")
        let before = document.matches.filter { $0.block < 3 }
        document.update(Array(items.prefix(3)) + [.prompt(text: "changed", date: nil)])
        #expect(document.matches == before)
    }

    @Test("Fold labels are not searched")
    func labelsSkipped() {
        let document = makeDocument(items)
        document.search("more lines")
        #expect(document.matches.isEmpty)
    }
}
