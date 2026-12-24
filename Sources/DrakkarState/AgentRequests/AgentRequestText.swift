import DrakkarModel
import Foundation

extension AgentRequestText {
    /// The box's last line: `claude in drakkar · main · Today 11:02`.
    package static func author(_ author: AgentChangeAuthor, now: Date, calendar: Calendar = .current) -> String {
        "\(author.agent.name) in \(author.place) · \(AutomationsPage.runDate(author.savedAt, now: now, calendar: calendar))"
    }
}
