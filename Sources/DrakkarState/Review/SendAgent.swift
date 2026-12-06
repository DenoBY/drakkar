import DrakkarModel

/// A running agent Review's notes can go to, as Send and its menu name it.
package struct SendAgent {
    package let pane: PaneModel
    /// The name of the agent's tab: the one Rename gave it, else its session's title; `nil` without either.
    package let name: String?
    /// Its place among the target's running agents in tab order, from 1: an agent without a name goes by it.
    package let number: Int

    /// How long a name stays whole in Send's title.
    static let titleNameLength = 20

    /// `claude · tests`, `claude 3` without a name.
    package var label: String {
        Self.label(of: pane.kind, name: name, number: number)
    }

    /// ``label`` with a long name cut to ``titleNameLength`` characters, for Send's title.
    package var shortLabel: String {
        Self.label(of: pane.kind, name: name.map(Self.cut), number: number)
    }

    static func label(of kind: AgentKind, name: String?, number: Int) -> String {
        name.map { "\(kind.name) · \($0)" } ?? "\(kind.name) \(number)"
    }

    /// `Fix login redirect…` of `Fix login redirect on expired session`.
    static func cut(_ name: String) -> String {
        guard name.count > titleNameLength else { return name }
        var kept = String(name.prefix(titleNameLength - 1))
        while kept.last?.isWhitespace == true { kept.removeLast() }
        return kept + "…"
    }
}
