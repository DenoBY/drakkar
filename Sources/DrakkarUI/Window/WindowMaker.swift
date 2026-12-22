import DrakkarState

@MainActor
struct WindowMaker {
    // swiftlint:disable:previous ui_logic_whole_store - hands the store to the window controllers it makes
    let store: AppStore
    let pool: TerminalPool
    let hooks: WindowHooks
    /// The Welcome list, for the project picker under "+"; `nil` where "+" opens the folder panel.
    let projectList: WelcomeStore?

    func projectWindow(of model: WindowModel) -> ProjectWindowController {
        ProjectWindowController(model: model, store: store, pool: pool, hooks: hooks, projectList: projectList)
    }

    func scratch() -> ScratchWindowController {
        ScratchWindowController(store: store, pool: pool, hooks: hooks)
    }

    func hostWindow(on server: String, showing pane: PaneModel, of panes: HostLogPanes) -> HostLogWindowController {
        HostLogWindowController(server: server, pane: pane, store: store, pool: pool, panes: panes)
    }
}
