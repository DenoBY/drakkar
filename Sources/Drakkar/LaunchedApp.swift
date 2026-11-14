import DrakkarState
import DrakkarTerminal
import DrakkarUI

/// The stores and terminals ``AppDelegate`` built for one launch.
struct LaunchedApp {
    let store: AppStore
    let pool: TerminalPool
    /// The terminal engine every pane draws with.
    let terminalApp: TerminalApp
    let coordinator: WindowCoordinator
    /// The files of every project: the Files panel and the file tabs.
    let files: FilesWorkAreaProvider?
    /// This Mac's host as the hook server's receiver, whose turns of the agents follow what a scenario plays.
    let thisMac: EngineHooks
}
