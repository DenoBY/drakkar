import DrakkarCore

extension FilesStore {
    /// Takes the caret of the active editor, for the status bar, and the lines it selects, for Ask.
    ///
    /// - Parameters:
    ///   - document: The file the editor shows.
    ///   - position: The caret, the start of the selection.
    ///   - selection: Length of the selection in UTF-16 units.
    ///   - end: Where the selection ends; `nil` for a caret.
    package func caretMoved(
        _ document: EditorDocument,
        to position: BufferPosition,
        selection: Int,
        end: BufferPosition? = nil
    ) {
        if document.caret != position { document.caret = position }
        if document.selectionLength != selection { document.selectionLength = selection }
        document.selectionEnd = end ?? position
        tellAsk(document)
    }

    /// Tells Ask the lines selected in `document` while its tab is in front in Workspaces; none for a caret.
    func tellAsk(_ document: EditorDocument) {
        guard let project, project.filesView.mode == .workspaces, project.model.activeTabID == document.id else {
            return
        }
        project.askSelected(document.selectedCode, in: document.copy)
    }
}

extension EditorDocument {
    /// The whole lines the selection touches, as Ask takes them; `nil` for a caret.
    ///
    /// A selection that ends at the start of a line leaves that line out.
    package var selectedCode: AskCode? {
        guard selectionLength > 0 else { return nil }
        let first = caret.line
        var last = max(first, selectionEnd.line)
        if selectionEnd.column == 0, last > first { last -= 1 }
        return AskCode(path: path, lines: (first + 1)...(last + 1), of: buffer)
    }
}
