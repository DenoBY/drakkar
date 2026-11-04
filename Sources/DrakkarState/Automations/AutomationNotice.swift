import DrakkarCore
import DrakkarServices
import Foundation

/// What Drakkar tells of automations, connections and the Inbox; the presenter gives the words their links.
package enum AutomationNotice: Sendable, Hashable {
    /// An automation changed outside the form and waits for Allow; `Show` leads there.
    case changed(automation: UUID, name: String)
    /// A result came to the Inbox; `Show` opens it.
    case inboxItem(item: UUID, automation: String, title: String, tone: NoticeMessage.Tone)
    /// An item went to Archive; `Undo` brings it back, with the answer `Not a task` took.
    case archived(item: UUID, title: String, clearsAnswer: Bool)
    /// An automation went to the Trash; `Undo` brings it back.
    case deleted(AutomationDeletion)
    /// A connection was deleted; `Undo` brings it back, and the automations it stopped go on.
    case connectionDeleted(name: String, stopped: [String])

    /// The notice's two lines.
    package var words: (title: String, detail: String?) {
        switch self {
        case .changed(_, let name): ("\(name) changed", "It waits for Allow.")
        case .inboxItem(_, let automation, let title, _): (automation, title)
        case .archived(_, let title, _): ("Archived", title)
        case .deleted(let deletion): ("Deleted \(deletion.name)", "Its folder went to the Trash.")
        case .connectionDeleted(let name, let stopped):
            ("Deleted \(name)", stopped.isEmpty ? nil : "\(stopped.joined(separator: ", ")) stopped.")
        }
    }

    /// Whether leaving unanswered counts as missed: a change waits for the user, a reply to their own action does not.
    var awaitsReaction: Bool {
        switch self {
        case .changed, .inboxItem: true
        case .archived, .deleted, .connectionDeleted: false
        }
    }
}

/// What the Settings page shows of an automation when another part of the app sends the user there.
package struct AutomationShowRequest: Sendable, Hashable {
    /// The part of the page.
    package enum Page: Sendable, Hashable {
        /// General, where the yellow block of Allow is too.
        case general
        case tools
        /// Runs, with this run open; `nil` for none.
        case runs(UUID?)
    }

    package var automation: UUID
    package var page: Page

    package init(automation: UUID, page: Page) {
        self.automation = automation
        self.page = page
    }
}
