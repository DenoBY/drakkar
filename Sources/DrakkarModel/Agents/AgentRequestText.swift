/// The words of an agent's request, the same for everything an agent changes: the notice's title and the yellow box.
package struct AgentRequestText: Sendable, Hashable {
    package var verb: AgentRequestVerb
    /// What it changes, in one word: `rule`, `connection`, `automation`.
    package var noun: String
    /// True when one request changes several of them, answered together.
    package var isPlural: Bool

    package init(_ verb: AgentRequestVerb, _ noun: String, isPlural: Bool = false) {
        self.verb = verb
        self.noun = noun
        self.isPlural = isPlural
    }

    /// `Claude wants to change an automation · Morning logs`.
    package func title(by agent: AgentKind, of name: String) -> String {
        let article = noun.first.map { "aeiou".contains($0) } == true ? "an" : "a"
        let what = isPlural ? "\(noun)s" : "\(article) \(noun)"
        return "\(agent.displayName) wants to \(verb.rawValue) \(what) · \(name)"
    }

    package static func notYet(_ change: String = "the change", of subject: String, in place: String) -> String {
        "Not changed yet: \(change) waits for the user's Allow, and \(subject) works as it was until then. Tell the "
            + "user to click Allow in \(place)."
    }

    /// `The agent wants to change this rule. It works as it is until you allow it:`, before `hasRows` rows.
    package func head(hasRows: Bool) -> String {
        let (these, they, them) =
            isPlural ? ("these \(noun)s", "They work", "them") : ("this \(noun)", "It works", "it")
        let asIs = isPlural ? "as they are" : "as it is"
        let until = verb == .add ? "\(they) only after you allow \(them)" : "\(they) \(asIs) until you allow \(them)"
        return "The agent wants to \(verb.rawValue) \(these). \(until)\(hasRows ? ":" : ".")"
    }
}
