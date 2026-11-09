import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `backlog.*` group: a project's backlog, kept by the host.
///
/// The method is `backlog.<case>`; its params are the call itself. A change is laid over what the host keeps, task
/// by task.
package enum BacklogCall: Codable, Hashable, Sendable {
    /// The project's backlog, on a stream: it can outgrow an RPC frame.
    case load(project: String)
    case change(project: String, changes: BacklogChanges)

    /// The method's name.
    package var method: String {
        switch self {
        case .load: "backlog.load"
        case .change: "backlog.change"
        }
    }

    /// The project the call is about, normalized.
    package var project: String {
        switch self {
        case .load(let project), .change(let project, _): project
        }
    }
}

/// The answer to `backlog.change`.
package struct BacklogChangeAnswer: Codable, Hashable, Sendable {
    /// The tasks added under a number another client took meanwhile: each has the next free number instead.
    package var renumbered: [Renumbering]

    /// A task the host numbered anew.
    package struct Renumbering: Codable, Hashable, Sendable {
        /// The number the client gave the task.
        package var from: Int
        /// The number the task has on the host.
        package var to: Int

        package init(from: Int, to: Int) {
            self.from = from
            self.to = to
        }
    }

    package init(renumbered: [Renumbering]) {
        self.renumbered = renumbered
    }

    private enum CodingKeys: String, CodingKey {
        case renumbered
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        renumbered = try container.decodeIfPresent([Renumbering].self, forKey: .renumbered) ?? []
    }
}

/// A call of `review.notes.*`: Review's notes and drafts of a project's copies, kept by the host.
///
/// A change is laid over what the host keeps, note by note and draft by draft.
package enum ReviewNotesCall: Codable, Hashable, Sendable {
    /// The project's notes by copy, on a stream: they can outgrow an RPC frame.
    case load(project: String)
    case change(project: String, changes: ReviewNotesChanges)
    /// Drops everything kept for a project Drakkar no longer lists.
    case forget(project: String)

    /// The method's name.
    package var method: String {
        switch self {
        case .load: "review.notes.load"
        case .change: "review.notes.change"
        case .forget: "review.notes.forget"
        }
    }

    /// The project the call is about, normalized.
    package var project: String {
        switch self {
        case .load(let project), .change(let project, _), .forget(let project): project
        }
    }

    /// Whether a method is of this group.
    package static func isOne(_ method: String) -> Bool {
        method.hasPrefix("review.notes.")
    }
}

/// A call of the `preferences.*` group: what Drakkar keeps about each project, kept by the host.
///
/// A change is laid over the project's entry setting by setting.
package enum PreferencesCall: Codable, Hashable, Sendable {
    /// Every project's entry, on a stream: they can outgrow an RPC frame.
    case load
    case change(ProjectPreferencesChange)

    /// The method's name.
    package var method: String {
        switch self {
        case .load: "preferences.load"
        case .change: "preferences.change"
        }
    }
}

/// The payload of an event of the `backlog`, `reviewNotes` and `preferences` topics: who made the change, so a
/// client reads again only what another client changed.
package struct StorageEventPayload: Codable, Hashable, Sendable {
    /// The connection of the client that made the change, as its handshake named it.
    package var origin: String

    package init(origin: String) {
        self.origin = origin
    }
}
