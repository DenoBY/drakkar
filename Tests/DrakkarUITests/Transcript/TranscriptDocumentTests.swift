import DrakkarModel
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
        #expect(document.prompts == [1, 4])
        for index in 1..<document.blocks.count {
            #expect(document.tops[index] == document.tops[index - 1] + document.blocks[index - 1].layout.height)
        }
        #expect(document.block(at: document.tops[2] + 1) == 2)
        #expect(document.block(at: -5) == 0)
        #expect(document.prompt(containing: 0) == nil)
        #expect(document.prompt(containing: 2) == 0)
        #expect(document.prompt(containing: 5) == 1)
    }

    @Test("Unfolding a block grows it and moves only the blocks below")
    func unfold() {
        let document = makeDocument(items)
        let before = document.tops
        #expect(document.blocks[3].layout == .empty)
        document.setExpanded(true, block: 2)
        #expect(document.tops[...2] == before[...2])
        #expect(document.tops[4] > before[4])
        #expect(document.isAllExpanded)
        document.setAllExpanded(false)
        #expect(document.tops == before)
    }

    @Test("A line over several steps opens to a row each; a step opens by itself; a line over one opens both")
    func steps() {
        let call = { (id: String) in
            TranscriptItem.toolCall(
                ToolCall(id: id, name: "Bash", argument: id, output: "a\nb;", state: .succeeded, role: .shell)
            )
        }
        let document = makeDocument([call("1"), call("2"), .answer(markdown: "So."), call("3")])
        document.setExpanded(true, block: 0)
        #expect(document.blocks.map(\.layout.rows.count) == [1, 1, 1, 1, 1, 0])
        document.setExpanded(true, block: 2)
        #expect(document.blocks[2].layout.rows.count == 4)
        document.setExpanded(true, block: 4)
        #expect(document.blocks[5].layout.rows.count == 4)
        document.setExpanded(false, block: 0)
        #expect(document.blocks.map(\.layout.rows.count) == [1, 0, 0, 1, 1, 4])
    }

    @Test("A line keeps open as its live turn adds steps")
    func liveSteps() {
        let call = { (id: String) in
            TranscriptItem.toolCall(ToolCall(id: id, name: "Bash", argument: id, state: .succeeded, role: .shell))
        }
        let document = makeDocument([call("1"), call("2")])
        document.setExpanded(true, block: 0)
        #expect(document.update([call("1"), call("2"), call("3")]) == 0)
        #expect(document.blocks.map(\.layout.rows.count) == [1, 1, 1, 1])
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
        #expect(document.update(items) == 3)
        #expect(document.blocks.count == 7)
        #expect(document.blocks[2].isExpanded && document.blocks[3].isExpanded)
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
        #expect(document.reveal(match) == match.block - 1)
        #expect(document.blocks[match.block].isExpanded)
        #expect(document.reveal(match) == nil)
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
        // Cancelled inside the task: one cancelled from here can finish its search before the cancel lands.
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return await TranscriptDocument.find("OUT", in: lines)
        }
        #expect(await cancelled.value.isEmpty)
    }

    @Test("New lines keep the matches of the blocks before them until the search runs again")
    func updateKeepsEarlierMatches() {
        let document = makeDocument(items)
        document.search("e")
        let before = document.matches.filter { $0.block < 4 }
        document.update(Array(items.prefix(3)) + [.prompt(text: "changed", date: nil)])
        #expect(document.matches == before)
    }

    @Test("A command that titles its step is found once, in the command under it")
    func commandFoundOnce() throws {
        let call = ToolCall(id: "1", name: "Bash", argument: "make all", output: "OK", state: .succeeded, role: .shell)
        let document = makeDocument([.toolCall(call)])
        document.search("make")
        #expect(document.matches.map(\.line) == [1])
        document.reveal(try #require(document.matches.first))
        #expect(document.blocks[1].isExpanded)
    }

    @Test("Fold labels are not searched")
    func labelsSkipped() {
        let document = makeDocument(items)
        document.search("more lines")
        #expect(document.matches.isEmpty)
    }

    /// Eight columns of long words: wider than 800 pt even with every cell wrapped.
    private var wideTable: String {
        let cell = " abcdefghijklmnopqrst |"
        let head = "|" + String(repeating: cell, count: 8)
        let body = "|" + String(repeating: cell, count: 7) + " abcdefghijklmnopqrst hidden |"
        return [head, "|" + String(repeating: "---|", count: 8), body].joined(separator: "\n")
    }

    @Test("Search finds text in table cells, not across two of them")
    func searchCells() throws {
        let document = makeDocument([.answer(markdown: "| ab | cd |\n|---|---|\n| ef | gh |")])
        document.search("gh")
        let match = try #require(document.matches.first)
        let y = try #require(document.y(of: match))
        // Top rule, header, rule, then the row with the match.
        #expect(y == 3 * TranscriptStyle().lineHeight)
        document.search("bc")
        #expect(document.matches.isEmpty)
    }

    @Test("A match in the hidden part of a wide table gives where to scroll it")
    func spanInWideTable() throws {
        let document = makeDocument([.answer(markdown: wideTable)])
        document.search("hidden")
        let match = try #require(document.matches.first)
        let (strip, span) = try #require(document.span(of: match))
        #expect(span.lowerBound > strip.visibleWidth)
        #expect(span.upperBound <= strip.contentWidth)
        #expect(abs(span.upperBound - span.lowerBound - 6 * TranscriptStyle().charWidth) < 0.01)
        document.setOffset(span.lowerBound - strip.visibleWidth / 3, of: strip, block: match.block)
        let offset = document.offset(of: strip, block: match.block)
        #expect(offset > 0 && offset <= strip.maxOffset)
        #expect(span.upperBound <= offset + strip.visibleWidth)
    }

    @Test("Sideways scroll stays within the strip and survives a relayout")
    func stripOffsets() throws {
        let document = makeDocument([.answer(markdown: wideTable)])
        let strip = try #require(document.blocks[0].layout.strips.first)
        document.setOffset(-10, of: strip, block: 0)
        #expect(document.offset(of: strip, block: 0) == 0)
        document.setOffset(.greatestFiniteMagnitude, of: strip, block: 0)
        #expect(document.offset(of: strip, block: 0) == strip.maxOffset)
        document.geometry = TranscriptStyle().geometry(width: 1000)
        let wider = try #require(document.blocks[0].layout.strips.first)
        #expect(wider.maxOffset < strip.maxOffset)
        #expect(document.offset(of: wider, block: 0) == wider.maxOffset)
    }

    @Test("A match far into one long line of output unfolds its step")
    func revealInLongLine() throws {
        let line = (1...400).map { "w\($0)" }.joined(separator: " ")
        let call = ToolCall(id: "1", name: "Bash", argument: "x", output: line, state: .succeeded)
        let document = makeDocument([.toolCall(call)])
        document.search("w399")
        let match = try #require(document.matches.first)
        document.reveal(match)
        #expect(document.blocks[1].isExpanded)
        #expect(document.y(of: match) != nil)
    }

    @Test("Search finds code in an edit's folded rows, unfolds it, and scrolls past the numbers to a wide match")
    func searchInEdit() throws {
        let lines = (1...10).map { (number: Int) in
            let text = number == 9 ? String(repeating: "pad ", count: 60) + "needle" : "line \(number)"
            return DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: number)
        }
        let hunk = Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 10, header: "", lines: lines)
        let edit = FileEdit(id: "1", path: "a.txt", hunks: [hunk], additions: 10, deletions: 0)
        let document = makeDocument([.edit(edit)])
        document.search("needle")
        let match = try #require(document.matches.first)
        #expect(match.range == 240..<246)
        document.reveal(match)
        #expect(document.blocks[0].isExpanded)
        let (strip, span) = try #require(document.span(of: match))
        let geometry = try #require(document.geometry)
        let inset = geometry.codeInset(of: document.blocks[0].content.lines[match.line])
        #expect(abs(span.lowerBound - inset - 240 * geometry.charWidth) < 0.01)
        #expect(span.upperBound <= strip.contentWidth)
    }
}
