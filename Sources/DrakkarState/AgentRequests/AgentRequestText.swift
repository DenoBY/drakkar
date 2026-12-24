import DrakkarCore
import DrakkarModel
import Foundation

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

    /// `claude wants to change an automation · Morning logs`.
    package func title(by agent: AgentKind, of name: String) -> String {
        let article = noun.first.map { "aeiou".contains($0) } == true ? "an" : "a"
        let what = isPlural ? "\(noun)s" : "\(article) \(noun)"
        return "\(agent.name) wants to \(verb.rawValue) \(what) · \(name)"
    }

    /// `The agent wants to change this rule. It works as it is until you allow it:`, before `hasRows` rows.
    package func head(hasRows: Bool) -> String {
        let (these, they, them) =
            isPlural ? ("these \(noun)s", "They work", "them") : ("this \(noun)", "It works", "it")
        let asIs = isPlural ? "as they are" : "as it is"
        let until = verb == .add ? "\(they) only after you allow \(them)" : "\(they) \(asIs) until you allow \(them)"
        return "The agent wants to \(verb.rawValue) \(these). \(until)\(hasRows ? ":" : ".")"
    }

    /// The box's last line: `claude in drakkar · main · Today 11:02`.
    package static func author(_ author: AgentChangeAuthor, now: Date, calendar: Calendar = .current) -> String {
        // A request made of what an older Drakkar kept knows neither the place nor the time.
        let place = author.place.isEmpty ? author.agent.name : "\(author.agent.name) in \(author.place)"
        guard author.savedAt > .distantPast else { return place }
        return "\(place) · \(AutomationsPage.runDate(author.savedAt, now: now, calendar: calendar))"
    }
}
