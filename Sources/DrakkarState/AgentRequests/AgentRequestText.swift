import DrakkarCore
import DrakkarModel
import Foundation

/// The words of an agent's request, the same for everything an agent changes: the notice's title and the yellow box.
package struct AgentRequestText: Sendable, Hashable {
    package var verb: AgentRequestVerb
    /// What it changes, in one word: `rule`, `connection`, `automation`.
    package var noun: String

    package init(_ verb: AgentRequestVerb, _ noun: String) {
        self.verb = verb
        self.noun = noun
    }

    /// `claude wants to change an automation · Morning logs`.
    package func title(by agent: AgentKind, of name: String) -> String {
        let article = noun.first.map { "aeiou".contains($0) } == true ? "an" : "a"
        return "\(agent.name) wants to \(verb.rawValue) \(article) \(noun) · \(name)"
    }

    /// `The agent wants to change this rule. It works as it is until you allow it:`, before `hasRows` rows.
    package func head(hasRows: Bool) -> String {
        let until = verb == .add ? "It works only after you allow it" : "It works as it is until you allow it"
        return "The agent wants to \(verb.rawValue) this \(noun). \(until)\(hasRows ? ":" : ".")"
    }

    /// The box's last line: `claude in drakkar · main · Today 11:02`.
    package static func author(_ author: AgentChangeAuthor, now: Date, calendar: Calendar = .current) -> String {
        "\(author.agent.name) in \(author.place) · \(AutomationsPage.runDate(author.savedAt, now: now, calendar: calendar))"
    }
}
