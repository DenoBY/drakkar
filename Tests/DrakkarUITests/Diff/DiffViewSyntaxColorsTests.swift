import DrakkarCore
import DrakkarModel
import DrakkarUI
import Testing

private func document(path: String = "app.py") -> DiffDocument {
    let line = DiffLine(kind: .added, text: "x = 1", oldNumber: nil, newNumber: 1)
    let hunk = Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, header: "", lines: [line])
    return DiffDocument(
        diff: FileDiff(change: FileChange(path: path, kind: .added), hunks: [hunk]),
        newFileLines: [line.text]
    )
}

@Test("Setting a document leaves highlighting to a background task; rows are plain until it ends")
func highlightsInBackground() async {
    let view = DiffView()
    view.document = document()
    #expect(view.syntaxColors.tokens(for: .new(1)).isEmpty)
    await view.syntaxColorsReady()
    #expect(!view.syntaxColors.tokens(for: .new(1)).isEmpty)
}

@Test("Colours highlighted for an earlier document are ignored")
func staleColoursIgnored() async {
    let view = DiffView()
    view.document = document()
    let first = view.documentGeneration
    view.document = document(path: "notes.unknownext")
    await view.syntaxColorsReady()
    view.applySyntaxColors(DiffSyntaxColors(document: document()), generation: first)
    #expect(view.syntaxColors.tokens(for: .new(1)).isEmpty)
}
