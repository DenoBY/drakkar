import Foundation

extension ProjectStore {
    /// The conversations about the code of the place's copies, made on first use.
    package var ask: AskStore {
        if let askStore { return askStore }
        let store = AskStore(project: self)
        askStore = store
        return store
    }

    /// Tells Ask the code selected in `copy`, `nil` once nothing is; Ask is made only for a selection.
    package func askSelected(_ code: AskCode?, in copy: URL) {
        guard code != nil || askStore != nil else { return }
        ask.select(code, in: copy)
    }

    /// Shows the Ask panel and asks the window for the keyboard in its field: Ask about lines, Ask about file, ⇧⌘A.
    ///
    /// - Parameters:
    ///   - code: The code the next question is about; `nil` keeps the live selection.
    ///   - copy: The copy `code` is in.
    package func askInPanel(about code: AskCode? = nil, in copy: URL? = nil) {
        if let code, let copy { ask.askAbout(code, in: copy) }
        let tab = tabStore
        tab.viewState.showAskPanel()
        tab.viewState.askFieldRequests += 1
    }
}
