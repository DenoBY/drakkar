import AppKit
import DrakkarCore
import DrakkarState

/// Language features of one editor: completion, signature help, go to definition.
final class EditorLanguageController {
    private weak var pane: EditorPane?

    init(pane: EditorPane) {
        self.pane = pane
    }

    /// Closes the completion list and signature hint; true when one was open.
    @discardableResult
    func closePopups() -> Bool {
        false
    }

    func handle(_ key: CodeTextView.CompletionKey) -> Bool {
        false
    }

    func requestCompletion() {}

    func nextPlaceholder() -> Bool {
        false
    }

    func textChanged() {}

    func selectionChanged() {}

    func goToDefinition(at position: BufferPosition) {}
}
