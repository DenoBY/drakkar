import DrakkarModel

enum CodexThreadStatus: Hashable, Sendable {
    case idle
    case active
    /// The window asks the user something.
    case waiting
    case failed
    case other

    init?(_ value: JSONValue?) {
        guard let type = value?["type"]?.stringValue else { return nil }
        switch type {
        case "idle": self = .idle
        case "active":
            let flags = (value?["activeFlags"]?.arrayValue ?? []).compactMap(\.stringValue)
            self = flags.contains { $0.hasPrefix("waitingOn") } ? .waiting : .active
        case "systemError": self = .failed
        default: self = .other
        }
    }

    var isActive: Bool { self == .active || self == .waiting }
}
