import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol AskProject: AnyObject {
    var model: ProjectModel { get }
    var askChoices: [AgentKind] { get }
    var askMachine: HostID? { get }
    func lastAskModel(of agent: AgentKind) -> String?
    func keepAskModel(_ id: String?, of agent: AgentKind)
    func workspace(of tab: TabModel) -> WorkspaceModel
    var placeClient: HostClient? { get }
    var isShowingTabs: Bool { get }
    var copiesWereListed: Bool { get }
    var fileInFront: (code: AskCode, copy: URL)? { get }
    func openSession(_ start: AgentStart, of agent: AgentKind, in copy: WorkspaceModel, directory: URL)
}

extension ProjectStore: AskProject {
    package var askChoices: [AgentKind] {
        app?.agentChoices(for: .ask, on: askMachine) ?? [appSettings.mainAgent(for: .ask)]
    }
    var askMachine: HostID? { model.services.server?.id }
    func lastAskModel(of agent: AgentKind) -> String? { appSettings.askModels[agent] }
    func keepAskModel(_ id: String?, of agent: AgentKind) {
        guard let app, app.settings.askModels[agent] != id else { return }
        var updated = app.settings
        updated.askModels[agent] = id
        app.settingsApp.saveSoon(updated)
    }
    var isShowingTabs: Bool { viewState.mode == .workspaces }
    var copiesWereListed: Bool { watch.copiesWereListed }
}

extension ProjectStore {
    /// The file the tab in front shows, in the editor or in a diff, which a question goes with while no lines are
    /// selected; `nil` for a file of a commit and a deleted one.
    package var fileInFront: (code: AskCode, copy: URL)? {
        guard isShowingTabs, let tab = model.activeTab else { return nil }
        if let diff = tab.reviewDiff {
            guard diff.commit == nil, let shown = review?.changes(showing: diff)?.selection(of: diff.path),
                shown.file.kind != .deleted
            else { return nil }
            return (AskCode(path: diff.path), diff.copy)
        }
        guard tab.isFile, let document = files?.active else { return nil }
        return (AskCode(path: document.path), document.copy)
    }

    /// The conversations about the code of the place's copies, made on first use.
    package var ask: AskStore {
        if let askStore { return askStore }
        let store = AskStore(project: self, models: app?.agentModels ?? AgentModelsStore())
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
