import DrakkarModel
import DrakkarUI
import Testing

/// Lines `line 1` … `line 20`, changed by `editedDiff`.
private let oldLines = (1...20).map { "line \($0)" }

/// Line 10 rewritten, line 18 removed; one line of context, like `git diff -U1`.
private let editedDiff = [
    "diff --git a/notes.txt b/notes.txt",
    "index 1111111..2222222 100644",
    "--- a/notes.txt",
    "+++ b/notes.txt",
    "@@ -9,3 +9,3 @@",
    " line 9",
    "-line 10",
    "+line 10 changed",
    " line 11",
    "@@ -17,3 +17,2 @@ section",
    " line 17",
    "-line 18",
    " line 19",
].joined(separator: "\n")

private var newLines: [String] {
    var lines = oldLines
    lines[9] = "line 10 changed"
    lines.remove(at: 17)
    return lines
}

private func document(withText: Bool = true) -> DiffDocument {
    let diff = GitParser.unifiedDiff(editedDiff)[0]
    return DiffDocument(diff: diff, newFileLines: withText ? newLines : nil)
}

/// A compact picture of rows: `fold 8`, `@@ …`, `- 10`, `+ 10`, `  17` (new numbers, old for removed).
private func sketch(_ rows: [DiffRow]) -> [String] {
    rows.map { row in
        switch row {
        case .fold(let fold): "fold \(fold.hiddenCount)"
        case .hunkHeader(let text): text
        case .line(let line):
            switch line.kind {
            case .context: "  \(line.newNumber ?? 0)"
            case .added: "+ \(line.newNumber ?? 0)"
            case .removed: "- \(line.oldNumber ?? 0)"
            }
        }
    }
}

@Test("Changes folds the gaps around hunks, without @@ lines")
func changesMode() {
    let rows = DiffRowBuilder.rows(for: document(), mode: .changes)
    #expect(
        sketch(rows) == [
            "fold 8", "  9", "- 10", "+ 10", "  11",
            "fold 5", "  17", "- 18", "  18",
            "fold 1",
        ]
    )
}

@Test("Context lines of a gap carry their old and new numbers")
func gapNumbers() {
    let rows = DiffRowBuilder.rows(for: document(), mode: .changes, revealed: [2: DiffGapReveal(above: 40)])
    let last = rows.last?.line
    #expect(last?.text == "line 20")
    #expect(last?.oldNumber == 20)
    #expect(last?.newNumber == 19)
}

@Test("A fully opened gap joins its hunk to the one above, without an @@ line")
func openedGapDropsHeader() {
    let rows = DiffRowBuilder.rows(for: document(), mode: .changes, revealed: [1: DiffGapReveal(above: 40)])
    #expect(
        sketch(rows) == [
            "fold 8", "  9", "- 10", "+ 10", "  11",
            "  12", "  13", "  14", "  15", "  16", "  17", "- 18", "  18",
            "fold 1",
        ]
    )
}

@Test("Opening a long gap reveals 40 lines from its top")
func expansionStep() {
    let longOld = (1...120).map { "row \($0)" }
    var longNew = longOld
    longNew[99] = "row 100 changed"
    let text = [
        "diff --git a/long.txt b/long.txt",
        "--- a/long.txt",
        "+++ b/long.txt",
        "@@ -99,3 +99,3 @@",
        " row 99",
        "-row 100",
        "+row 100 changed",
        " row 101",
    ].joined(separator: "\n")
    let document = DiffDocument(diff: GitParser.unifiedDiff(text)[0], newFileLines: longNew)
    let rows = DiffRowBuilder.rows(
        for: document,
        mode: .changes,
        revealed: [0: DiffGapReveal(above: DiffRowBuilder.expansionStep)]
    )
    #expect(rows.first?.line?.newNumber == 1)
    #expect(rows[39].line?.newNumber == 40)
    guard case .fold(let fold) = rows[40] else {
        Issue.record("expected a fold after the revealed lines")
        return
    }
    #expect(fold.hiddenCount == 58)
    #expect(fold.label == "58 unchanged lines")
}

@Test("A gap opens from each end, and the strip stays between the lines until they meet")
func gapOpensFromBothEnds() {
    let partly = DiffRowBuilder.rows(
        for: document(),
        mode: .changes,
        revealed: [1: DiffGapReveal(above: 1, below: 2)]
    )
    #expect(
        sketch(partly) == [
            "fold 8", "  9", "- 10", "+ 10", "  11",
            "  12", "fold 2", "  15", "  16", "  17", "- 18", "  18",
            "fold 1",
        ]
    )
    let met = DiffRowBuilder.rows(for: document(), mode: .changes, revealed: [1: DiffGapReveal(above: 3, below: 9)])
    #expect(sketch(met).contains("fold 5") == false)
    #expect(sketch(met).filter { $0 == "  14" }.count == 1)
}

@Test("The gaps at the ends of the file open on their one side with code; a short fold opens whole")
func foldSides() {
    let folds = DiffRowBuilder.rows(for: document(), mode: .changes).compactMap { row -> DiffFold? in
        if case .fold(let fold) = row { fold } else { nil }
    }
    #expect(folds.map(\.sides) == [[.below], [.above, .below], [.above]])
    #expect(folds.allSatisfy { $0.steps.isEmpty })
    #expect(folds[0].label == "8 unchanged lines · ↵ expands")
    #expect(folds[0].side(preferring: .above) == .below)
    let long = DiffFold(gap: 1, hiddenCount: 78, canExpand: true)
    #expect(long.steps == [.above, .below])
    #expect(DiffFoldSide.above.stepLabel == "↓ 40")
    #expect(DiffFoldSide.below.stepLabel == "↑ 40")
    #expect(long.label == "78 unchanged lines")
    #expect(DiffFold(gap: 1, hiddenCount: 1, canExpand: false).label == "1 unchanged line")
    #expect(DiffFold(gap: 1, hiddenCount: 7, canExpand: true, opensWithReturn: false).label == "7 unchanged lines")
}

@Test("Whole file shows every line of the file and the removed ones, without folds or @@ lines")
func wholeFileMode() {
    let rows = DiffRowBuilder.rows(for: document(), mode: .wholeFile)
    #expect(rows.count == newLines.count + 2)
    #expect(rows.allSatisfy { $0.line != nil })
    #expect(rows.compactMap { $0.line?.newNumber } == Array(1...19))
}

@Test("Final shows the new file with a changed bar and a cut tick where a line was removed")
func finalMode() {
    let rows = DiffRowBuilder.rows(for: document(), mode: .final)
    let lines = rows.compactMap(\.line)
    #expect(lines.count == newLines.count)
    #expect(lines.allSatisfy { $0.kind != .removed })
    #expect(lines[9].finalMarker == .modified)
    #expect(lines[9].changedRanges.isEmpty)
    #expect(lines[17].text == "line 19")
    #expect(lines[17].finalMarker == .cutAbove)
    #expect(lines.filter { $0.finalMarker != nil }.count == 2)
}

@Test("Code removed at the end of the file marks the bottom of the last line")
func cutAtEnd() {
    let text = [
        "diff --git a/tail.txt b/tail.txt",
        "--- a/tail.txt",
        "+++ b/tail.txt",
        "@@ -2,2 +2 @@",
        " two",
        "-three",
    ].joined(separator: "\n")
    let document = DiffDocument(diff: GitParser.unifiedDiff(text)[0], newFileLines: ["one", "two"])
    let lines = DiffRowBuilder.rows(for: document, mode: .final).compactMap(\.line)
    #expect(lines.map(\.text) == ["one", "two"])
    #expect(lines[1].finalMarker == .cutBelow)
    #expect(lines[1].change == .removed)
}

@Test("Without the full text gaps stay folded and cannot open")
func withoutText() {
    let rows = DiffRowBuilder.rows(
        for: document(withText: false),
        mode: .wholeFile,
        revealed: [1: DiffGapReveal(above: 40)]
    )
    let folds = rows.compactMap { row -> DiffFold? in
        if case .fold(let fold) = row { fold } else { nil }
    }
    #expect(folds.map(\.hiddenCount) == [8, 5])
    #expect(folds.allSatisfy { !$0.canExpand })
    #expect(folds[0].label == "8 unchanged lines")
}

@Test("A new file shows every line marked added")
func addedFile() {
    let text = [
        "diff --git a/new.txt b/new.txt",
        "new file mode 100644",
        "--- /dev/null",
        "+++ b/new.txt",
        "@@ -0,0 +1,2 @@",
        "+first",
        "+second",
    ].joined(separator: "\n")
    let document = DiffDocument(diff: GitParser.unifiedDiff(text)[0], newFileLines: ["first", "second"])
    #expect(sketch(DiffRowBuilder.rows(for: document, mode: .changes)) == ["+ 1", "+ 2"])
    let final = DiffRowBuilder.rows(for: document, mode: .final).compactMap(\.line)
    #expect(final.map(\.finalMarker) == [.added, .added])
}

@Test("A deleted file has nothing to show in Final")
func deletedFile() {
    let text = [
        "diff --git a/old.txt b/old.txt",
        "deleted file mode 100644",
        "--- a/old.txt",
        "+++ /dev/null",
        "@@ -1,2 +0,0 @@",
        "-first",
        "-second",
    ].joined(separator: "\n")
    let document = DiffDocument(diff: GitParser.unifiedDiff(text)[0], newFileLines: [])
    #expect(DiffRowBuilder.rows(for: document, mode: .final).isEmpty)
    #expect(sketch(DiffRowBuilder.rows(for: document, mode: .changes)) == ["- 1", "- 2"])
}

@Test("Changes are coloured added, modified or removed by their block")
func changeKinds() {
    let rows = DiffRowBuilder.rows(for: document(), mode: .changes)
    let changes = rows.compactMap(\.line).compactMap(\.change)
    #expect(changes == [.modified, .modified, .removed])
}

@Test("Block starts point at the first changed row of each block")
func blockStarts() {
    let rows = DiffRowBuilder.rows(for: document(), mode: .changes)
    #expect(DiffRowBuilder.blockStarts(rows) == [2, 7])
}

@Test("Line ids name removed lines by their old number and the rest by the new one")
func lineIDs() {
    let lines = DiffRowBuilder.rows(for: document(), mode: .changes).compactMap(\.line)
    #expect(lines.first { $0.kind == .removed }?.id == .old(10))
    #expect(lines.first { $0.kind == .added }?.id == .new(10))
    #expect(lines.first?.id == .new(9))
}

@Test("File text splits into lines like git counts them")
func splitLines() {
    #expect(DiffDocument.lines(of: "a\r\nb\n") == ["a", "b"])
    #expect(DiffDocument.lines(of: "a\n\nb") == ["a", "", "b"])
    #expect(DiffDocument.lines(of: "").isEmpty)
}

/// `.env` with its last line `API_URL=…` and the final line break dropped (or added, `dropped: false`).
private func finalBreakDocument(dropped: Bool) -> DiffDocument {
    let marker = "\\ No newline at end of file"
    let lines = [
        "diff --git a/.env b/.env",
        "--- a/.env",
        "+++ b/.env",
        "@@ -1,2 +1,2 @@",
        " PRODUCTION=false",
        "-API_URL=https://shop.by/api/v1",
    ]
    let tail = dropped ? ["+API_URL=https://shop.by/api/v1", marker] : [marker, "+API_URL=https://shop.by/api/v1"]
    let diff = GitParser.unifiedDiff((lines + tail).joined(separator: "\n") + "\n")[0]
    return DiffDocument(diff: diff, newFileLines: ["PRODUCTION=false", "API_URL=https://shop.by/api/v1"])
}

@Test("Only the line of the side without the final line break says so, in Changes, Whole file and Final")
func lineWithoutFinalBreak() {
    func noted(_ document: DiffDocument, _ mode: DiffMode) -> [String] {
        sketch(DiffRowBuilder.rows(for: document, mode: mode).filter { $0.line?.endsWithoutLineBreak == true })
    }
    let dropped = finalBreakDocument(dropped: true)
    #expect(noted(dropped, .changes) == ["+ 2"])
    #expect(noted(dropped, .wholeFile) == ["+ 2"])
    #expect(noted(dropped, .final) == ["+ 2"])
    let added = finalBreakDocument(dropped: false)
    #expect(noted(added, .changes) == ["- 2"])
    // Final shows only the new side, which has its line break.
    #expect(noted(added, .final).isEmpty)
    #expect(DiffRowBuilder.rows(for: document(), mode: .changes).allSatisfy { $0.line?.endsWithoutLineBreak != true })
}
