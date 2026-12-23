import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol AskProject: AnyObject {
    var model: ProjectModel { get }
    func workspace(of tab: TabModel) -> WorkspaceModel
    var placeClient: HostClient? { get }
    var shownMode: WorkMode { get }
    var reviewTarget: WorkspaceModel? { get }
    var copiesWereListed: Bool { get }
    var fileInFront: (code: AskCode, copy: URL)? { get }
    func openSession(_ start: AgentStart, of agent: AgentKind, in copy: WorkspaceModel, directory: URL)
}

extension ProjectStore: AskProject {
    var shownMode: WorkMode { viewState.mode }
    var reviewTarget: WorkspaceModel? { review?.target }
    var copiesWereListed: Bool { watch.copiesWereListed }
}

extension ProjectStore {
    /// The file the editor or Review's diff shows, which a question goes with while no lines are selected; `nil` for a
    /// file of a commit and a deleted one.
    package var fileInFront: (code: AskCode, copy: URL)? {
        switch shownMode {
        case .review:
            guard let review, let target = review.target, let shown = review.selection, shown.commit == nil,
                shown.file.kind != .deleted
            else { return nil }
            return (AskCode(path: shown.file.path), target.path)
        case .workspaces:
            guard model.activeTab?.isFile == true, let document = files?.active else { return nil }
            return (AskCode(path: document.path), document.copy)
        case .sessions, .backlog:
            return nil
        }
    }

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
