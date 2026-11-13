/// When automations run by their schedule: the setting at the head of Settings › Automations.
package enum AutomationRunMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// Also with Drakkar closed, through launchd.
    case always
    /// Only while Drakkar runs: the app starts the background program every minute.
    case whileOpen = "while_open"
    /// Never by a schedule; `Run now` still works.
    case off

    /// The name the interface gives it.
    package var title: String {
        switch self {
        case .always: "Always"
        case .whileOpen: "While Drakkar is open"
        case .off: "Off"
        }
    }
}
