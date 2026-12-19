/// The area the window shows: each mode replaces the whole work area (⌘1 Workspaces, ⌘2 Sessions, ⌘3 Backlog, Review from View › Review).
///
/// The raw value is saved with the project; a value this Drakkar does not know opens Workspaces.
package enum WorkMode: String, Sendable, Hashable, CaseIterable {
    case workspaces
    case sessions
    /// The changes of one copy; a folder without git has none.
    case review
    /// The project's backlog of tasks.
    case backlog

    /// Whether the mode has a side panel next to the rail; Sessions and Backlog fill the window.
    package var hasPanel: Bool {
        switch self {
        case .workspaces, .review: true
        case .sessions, .backlog: false
        }
    }
}
