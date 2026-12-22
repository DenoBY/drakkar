import AppKit
import DrakkarState

/// Drives the ⌘-hover link of one editor: asks the language server about the identifier under
/// the mouse and shows the answer on the code view; ⌘-click on it goes to the definition.
final class DefinitionLinkController {
    /// Pause on a word before the server is asked, so sweeping the mouse asks nothing.
    static let delay = Duration.milliseconds(80)

    private weak var pane: EditorPane?
    private var link = DefinitionLink()
    private var request: Task<Void, Never>?

    init(pane: EditorPane) {
        self.pane = pane
    }

    /// Only a ready server that finds definitions is asked; otherwise nothing becomes a link.
    private var canAsk: Bool {
        guard let pane, case .ready = pane.document.languageServer.status else { return false }
        return pane.store.languages.languageFeatures(of: pane.document)?.hasDefinition == true
    }

    private func word(at offset: Int?) -> Range<Int>? {
        guard let pane, let offset else { return nil }
        return DefinitionLink.identifier(at: offset, in: pane.codeView.string as NSString)
    }

    /// The mouse moved or ⌘ changed: the character under the mouse, `nil` off the text.
    func hover(at offset: Int?, isCommandDown: Bool) {
        perform(link.hover(canAsk ? word(at: offset) : nil, isCommandDown: isCommandDown))
    }

    func textChanged() {
        perform(link.textChanged())
    }

    /// ⌘-click at a character; true when it goes to a definition.
    ///
    /// A word the server has answered "nothing" for stays a plain ⌘-click. One it has not been
    /// asked about yet (a quick click) goes quietly: no notice if nothing is found.
    func click(at offset: Int) -> Bool {
        guard canAsk, let pane, let language = pane.language, let word = word(at: offset) else { return false }
        let answer = link.answer(for: word)
        guard answer != false else { return false }
        perform(link.hover(nil, isCommandDown: false))
        language.goToDefinition(at: pane.lineIndex.position(of: offset), quietly: answer == nil)
        return true
    }

    private func perform(_ action: DefinitionLink.Action) {
        switch action {
        case .none:
            break
        case .cancel:
            request?.cancel()
            request = nil
        case .request(let asked):
            request?.cancel()
            request = Task { [weak self] in
                try? await Task.sleep(for: Self.delay)
                guard !Task.isCancelled, let pane = self?.pane else { return }
                let position = pane.lineIndex.position(of: asked.word.lowerBound)
                let hasTarget = await pane.store.languages.hasDefinition(in: pane.document, at: position)
                // Re-check after await: ⌘ may be up, the mouse elsewhere or the text changed.
                guard !Task.isCancelled, let self else { return }
                if self.link.answered(asked, hasTarget: hasTarget) { self.show() }
            }
        }
        show()
    }

    private func show() {
        pane?.codeView.definitionLink = link.link.map { NSRange($0) }
    }
}
