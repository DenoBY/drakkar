import DrakkarCore

extension FilesStore {
    /// Takes the caret of the active editor, for the status bar.
    package func caretMoved(_ document: EditorDocument, to position: BufferPosition, selection: Int) {
        if document.caret != position { document.caret = position }
        if document.selectionLength != selection { document.selectionLength = selection }
    }
}
