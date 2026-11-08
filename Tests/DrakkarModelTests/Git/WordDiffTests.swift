import DrakkarModel
import Testing

struct WordDiffTests {
    @Test("A renamed argument is the only changed word")
    func singleWord() {
        let ranges = WordDiff.changedRanges(old: "    let total = sum(items)", new: "    let total = sum(values)")
        #expect(ranges.old == [20..<25])
        #expect(ranges.new == [20..<26])
    }

    @Test("Adjacent changed tokens merge into one range")
    func mergedRanges() {
        let ranges = WordDiff.changedRanges(old: "call(a.b)", new: "call(x->y)")
        #expect(ranges.old == [5..<8])
        #expect(ranges.new == [5..<9])
    }

    @Test("Offsets count UTF-16 units, so emoji take two")
    func utf16Offsets() {
        let ranges = WordDiff.changedRanges(old: "say 👋 hello world", new: "say 👋 goodbye world")
        #expect(ranges.old == [7..<12])
        #expect(ranges.new == [7..<14])
    }

    @Test("Unrelated lines get no highlight")
    func dissimilar() {
        let ranges = WordDiff.changedRanges(old: "// Configure the session", new: "return(request)")
        #expect(ranges.old.isEmpty)
        #expect(ranges.new.isEmpty)
    }

    @Test("A highlight covering most of the code is dropped")
    func tooMuchCoverage() {
        let ranges = WordDiff.changedRanges(old: "foo(a)", new: "bar(b)")
        #expect(ranges.old.isEmpty)
        #expect(ranges.new.isEmpty)
    }

    @Test("A pair whose added line is mostly new marks neither side")
    func pairDecidesTogether() {
        let ranges = WordDiff.changedRanges(
            old: "total = sum(items)",
            new: "total = sum(values) + weightedAverageOfEverythingElse(buffer, cache)"
        )
        #expect(ranges.old.isEmpty)
        #expect(ranges.new.isEmpty)
    }

    @Test("Blank lines and identical lines have no ranges")
    func blankAndIdentical() {
        #expect(WordDiff.changedRanges(old: "   ", new: "  x  ").old.isEmpty)
        let same = WordDiff.changedRanges(old: "same", new: "same")
        #expect(same.old.isEmpty && same.new.isEmpty)
    }

    @Test("Removed and added runs pair by position; unpaired lines stay plain")
    func applyPairsLines() {
        var hunk = Hunk(
            oldStart: 1,
            oldCount: 3,
            newStart: 1,
            newCount: 2,
            header: "",
            lines: [
                DiffLine(kind: .removed, text: "let a = 1", oldNumber: 1, newNumber: nil),
                DiffLine(kind: .removed, text: "let b = 2", oldNumber: 2, newNumber: nil),
                DiffLine(kind: .added, text: "let a = 10", oldNumber: nil, newNumber: 1),
                DiffLine(kind: .context, text: "x", oldNumber: 3, newNumber: 2),
                DiffLine(kind: .added, text: "let b = 20", oldNumber: nil, newNumber: 3),
            ]
        )
        WordDiff.apply(to: &hunk)
        #expect(hunk.lines.map(\.changedRanges) == [[8..<9], [], [8..<10], [], []])
    }

    @Test("A block's lines pair by position; the longer side's extra lines and an empty side have none")
    func blockPairsLines() {
        let ranges = WordDiff.changedRanges(
            old: ["let a = 1", "let b = 2"],
            new: ["let a = 10", "let b = 20", "let c = 3"]
        )
        #expect(ranges.old == [[8..<9], [8..<9]])
        #expect(ranges.new == [[8..<10], [8..<10], []])
        let inserted = WordDiff.changedRanges(old: [], new: ["let c = 3"])
        #expect(inserted.old.isEmpty)
        #expect(inserted.new == [[]])
    }

    @Test("A hunk gets the same highlights as pairing its lines one by one")
    func applyMatchesPairs() {
        let removed = ["let total = sum(items)", "call(a.b)", "// Configure the session", "say 👋 hello world"]
        let added = ["let total = sum(values)", "call(x->y)", "return(request)", "say 👋 goodbye world", "extra"]
        var lines: [DiffLine] = []
        for (shape, count) in [(1, 1), (2, 3), (4, 2), (0, 2), (3, 0)] {
            lines.append(DiffLine(kind: .context, text: "x", oldNumber: nil, newNumber: nil))
            lines += removed.prefix(shape).map { DiffLine(kind: .removed, text: $0, oldNumber: nil, newNumber: nil) }
            lines += added.prefix(count).map { DiffLine(kind: .added, text: $0, oldNumber: nil, newNumber: nil) }
        }
        var hunk = Hunk(oldStart: 1, oldCount: 0, newStart: 1, newCount: 0, header: "", lines: lines)
        WordDiff.apply(to: &hunk)
        // Each run of removed lines and the added run after it, paired by position.
        var expected = lines.map { _ in [Range<Int>]() }
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .removed else {
                index += 1
                continue
            }
            let removedStart = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let addedStart = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            for offset in 0..<min(addedStart - removedStart, index - addedStart) {
                let ranges = WordDiff.changedRanges(
                    old: lines[removedStart + offset].text,
                    new: lines[addedStart + offset].text
                )
                expected[removedStart + offset] = ranges.old
                expected[addedStart + offset] = ranges.new
            }
        }
        #expect(hunk.lines.map(\.changedRanges) == expected)
        #expect(expected.contains { !$0.isEmpty })
    }
}
