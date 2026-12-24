import DrakkarState

/// How the close questions name the programs that closing stops: `npm run dev`,
/// `npm run dev and vim notes.md`, `npm run dev, vim notes.md and 1 more`, or `a program` when no
/// command line could be read.
enum RunningPrograms {
    /// A piece of the phrase: a command line, set in mono, or the words around it.
    struct Part: Equatable {
        let text: String
        let isCommand: Bool
    }

    /// Command lines named before the rest is counted.
    static let named = 2

    /// The phrase for the programs of a tab.
    static func parts(_ programs: TabPrograms) -> [Part] {
        parts(names: programs.names, unnamed: programs.unnamed)
    }

    /// The phrase for `names` and `unnamed` more programs whose command lines are unknown.
    static func parts(names: [String], unnamed: Int) -> [Part] {
        let count = names.count + unnamed
        let shown = names.prefix(named)
        guard !shown.isEmpty else {
            return [Part(text: count == 1 ? "a program" : "\(count) programs", isCommand: false)]
        }
        let more = count - shown.count
        var parts: [Part] = []
        for (index, name) in shown.enumerated() {
            if index > 0 { parts.append(Part(text: more > 0 ? ", " : " and ", isCommand: false)) }
            parts.append(Part(text: name, isCommand: true))
        }
        if more > 0 { parts.append(Part(text: " and \(more) more", isCommand: false)) }
        return parts
    }

    static func askingHint(isAgentBusy: Bool, programs: TabPrograms?) -> String? {
        if isAgentBusy { return "Asks first: its agent is busy" }
        return programs.map { "Asks first: \(phrase($0)) \($0.count == 1 ? "is" : "are") running" }
    }

    /// The phrase as plain text, for a tooltip.
    static func phrase(_ programs: TabPrograms) -> String {
        parts(programs).map(\.text).joined()
    }

    /// The end of the sentence after the programs: `… is running in it; closing stops it.`, or
    /// `… are running in it; closing stops both.` (or `them`).
    static func consequence(count: Int) -> String {
        switch count {
        case 1: " is running in it; closing stops it."
        case 2: " are running in it; closing stops both."
        default: " are running in it; closing stops them."
        }
    }
}
