import DrakkarModel
import Foundation

extension AgentRequestText {
    /// The box's last line: `Claude in drakkar · main · Today 11:02`.
    package static func author(_ author: AgentChangeAuthor, now: Date, calendar: Calendar = .current) -> String {
        // A request made of what an older Drakkar kept knows neither the place nor the time.
        let place = author.place.isEmpty ? author.agent.displayName : "\(author.agent.displayName) in \(author.place)"
        guard author.savedAt > .distantPast else { return place }
        return "\(place) · \(AutomationsPage.runDate(author.savedAt, now: now, calendar: calendar))"
    }
}
