#if DEBUG
import DrakkarModel
import DrakkarState

/// What the harnesses and scenarios read of a project's Review.
extension ReviewStore {
    /// The file of the panel's changes the tab in front shows, once it is read.
    var selection: ReviewSelection? {
        selectedPath.flatMap { changes?.selection(of: $0) }
    }

    /// Opens the first changed file in the preview tab, as a click on it does.
    func openFirstFile() {
        let first = changes?.shownFiles.first?.path ?? agentFiles.files.first?.path
        if let first { select(first) }
    }

    @discardableResult
    func addNote(path: String, line: Int, onRemovedLine: Bool, code: String, text: String) -> LineNote? {
        guard let changes else { return nil }
        return notebook.addNote(
            path: path,
            line: line,
            onRemovedLine: onRemovedLine,
            code: code,
            text: text,
            at: changes.notesPlace
        )
    }
}
#endif
