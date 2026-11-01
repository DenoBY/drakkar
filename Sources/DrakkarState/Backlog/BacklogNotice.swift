import DrakkarCore
import Foundation

/// Changes of one kind an agent made to the backlog, told to the user in one notice: later changes of the same
/// kind from the same agent tab join it while it is on screen.
package struct BacklogNotice: Identifiable, Sendable, Hashable {
    /// What the agent did to the tasks.
    package enum Change: Sendable, Hashable {
        /// `backlog_add`.
        case added
        /// `backlog_update` that put a task in Done.
        case done
        /// `backlog_delete`.
        case deleted
    }

    /// A task the notice tells of.
    package struct Item: Sendable, Hashable {
        /// The task as the change left it; a deleted one as it was.
        package var task: BacklogTask
        /// Where a deleted task stood in the backlog, for Undo; `nil` for the other changes.
        package var index: Int?
    }

    package let id = UUID()
    package let change: Change
    /// The tab of the agent that made the changes.
    let tabID: UUID
    /// The root of the project whose backlog changed: a folder of several repositories, not its member.
    let projectRoot: URL
    /// Where the agent works: its workspace by the tools' name, or `main`.
    package let place: String
    /// The tasks, in the order the agent changed them.
    package internal(set) var items: [Item]
    /// When the last change joined.
    var changedAt: ContinuousClock.Instant
    /// The notice in the window that shows it; `nil` while only a macOS notification told of it.
    var shownAs: UUID?

    /// How long a notice of `change` stays: Undo of a Delete lasts two minutes, as the user's own Delete.
    static func lifetime(of change: Change) -> Duration {
        change == .deleted ? .seconds(120) : .seconds(6)
    }

    /// How long this notice stays.
    package var lifetime: Duration { Self.lifetime(of: change) }

    /// First line in the window: `Task added`, `Tasks added: 3`.
    package var title: String {
        let words =
            switch change {
            case .added: ("Task added", "Tasks added")
            case .done: ("Task done", "Tasks done")
            case .deleted: ("Task deleted", "Tasks deleted")
            }
        return items.count == 1 ? words.0 : "\(words.1): \(items.count)"
    }

    /// The titles of the tasks, in the order the agent changed them.
    private var titles: String {
        items.map(\.task.title).joined(separator: ", ")
    }

    /// Second line in the window: where the agent works, then the tasks; the place comes first, so a long title
    /// cut on the last line never cuts it.
    package var detail: String {
        "\(place) · \(titles)"
    }

    /// The body of the macOS notification, whose title already names the place.
    var notificationBody: String {
        "\(title) · \(titles)"
    }

    /// The task Show opens: the last one changed; `nil` for deleted tasks, which are gone.
    package var shownTask: Int? {
        change == .deleted ? nil : items.last?.task.number
    }
}
