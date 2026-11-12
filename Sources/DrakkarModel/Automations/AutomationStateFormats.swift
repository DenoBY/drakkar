#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What `automation-approvals.json` holds: the record of what the user allowed.
///
/// It lives outside the automations' folders on purpose: whatever can write a file of a folder, an agent's own tools
/// included, must not be able to allow that folder.
package struct AutomationApprovals: Codable, Sendable {
    /// The one version of a folder that may run, and what it held, to name what changes next.
    package struct Allowed: Codable, Sendable, Hashable {
        package struct File: Codable, Sendable, Hashable {
            package var path: String
            package var executable: Bool
            package var digest: String

            package init(path: String, executable: Bool, digest: String) {
                self.path = path
                self.executable = executable
                self.digest = digest
            }
        }

        package var hash: String
        /// The folder it was allowed in, which tells it from a copy with the same `id`; it allows nothing by itself.
        package var slug: String
        package var files: [File]
        package var runs: [AutomationRunItem]

        package init(hash: String, slug: String, files: [File], runs: [AutomationRunItem]) {
            self.hash = hash
            self.slug = slug
            self.files = files
            self.runs = runs
        }
    }

    package var version = 1
    /// By the automation's id in lowercase.
    ///
    /// One version each: an older one does not become allowed by coming back.
    package var approved: [String: Allowed] = [:]

    package init() {}

    package subscript(id: UUID) -> Allowed? {
        get { approved[id.uuidString.lowercased()] }
        set { approved[id.uuidString.lowercased()] = newValue }
    }
}

/// What `automation-enabled.json` holds: the ticks in the list.
package struct AutomationTicks: Codable, Sendable {
    package var version = 1
    /// The ticked automations by id in lowercase, sorted; one not listed, a new one included, is unticked.
    package var enabled: [String] = []
    /// When each ticked automation got its tick, by id in lowercase: a schedule counts firings from no earlier.
    package var tickedAt: [String: Date]?

    private enum CodingKeys: String, CodingKey {
        case version, enabled
        case tickedAt = "ticked_at"
    }

    package init() {}

    package func contains(_ id: UUID) -> Bool {
        enabled.contains(id.uuidString.lowercased())
    }

    /// When `id` got its tick; `nil` when it has none or has it from before this was kept.
    package func moment(of id: UUID) -> Date? {
        tickedAt?[id.uuidString.lowercased()]
    }

    package mutating func set(_ isEnabled: Bool, for id: UUID, at now: Date) {
        let key = id.uuidString.lowercased()
        let wasEnabled = enabled.contains(key)
        enabled.removeAll { $0 == key }
        if isEnabled {
            enabled.append(key)
            enabled.sort()
            // A second save of the same tick must not put off a firing that is already due.
            if !wasEnabled { tickedAt = (tickedAt ?? [:]).merging([key: now]) { _, new in new } }
        } else {
            tickedAt?[key] = nil
        }
    }
}

/// What `automation-schedule.json` holds: the times the scheduler keeps.
package struct AutomationScheduleTimes: Codable, Sendable {
    package struct Times: Codable, Sendable, Hashable {
        package var lastRun: Date?
        package var since: Date?

        private enum CodingKeys: String, CodingKey {
            case lastRun = "last_run"
            case since
        }

        package init(lastRun: Date? = nil, since: Date? = nil) {
            self.lastRun = lastRun
            self.since = since
        }
    }

    package var version = 1
    /// By the automation's id in lowercase.
    package var automations: [String: Times] = [:]

    package init() {}

    package subscript(id: UUID) -> Times {
        get { automations[id.uuidString.lowercased()] ?? Times() }
        set { automations[id.uuidString.lowercased()] = newValue }
    }
}

/// What `automation-mode.json` holds, written only by the window's side.
package struct AutomationModeContents: Codable, Sendable {
    package var version = 1
    package var mode = AutomationRunMode.always
    /// The Mac's clock a server's schedules read their times of day in; `nil` on a Mac, and on a server no Mac told
    /// yet, whose schedules read its own.
    package var timeZone: AutomationTimeZone?

    package init() {}
}

/// What `automation-trashed.json` holds: where the trash holds each automation folder and Inbox item the host deleted,
/// which only a restore of it takes back.
package struct AutomationTrashedFiles: Codable, Sendable {
    package var version = 1
    /// The path in the trash, by `automations/<slug>` or `inbox/<item id>`.
    package var files: [String: String] = [:]
    /// The keys, oldest first: past the limit the oldest go.
    package var order: [String] = []

    package init() {}
}

/// What `automation-change-notices.json` and `automation-app-change-notices.json` hold: the version of each
/// automation a banner already told of, so that one change gives one banner.
package struct AutomationChangeNotices: Codable, Sendable {
    package var version = 1
    /// The hash told of, by the automation's id in lowercase.
    package var hashes: [String: String] = [:]

    package init() {}

    package subscript(id: UUID) -> String? {
        get { hashes[id.uuidString.lowercased()] }
        set { hashes[id.uuidString.lowercased()] = newValue }
    }
}

/// What `agent-changes.json` holds: which agent saved which version, through Drakkar's tools.
///
/// It lives outside the automations' folders on purpose: what can write a file of a folder must not be able to name an
/// author for it. On this Mac only the app writes it, on a server only its host's tools; it allows nothing.
package struct AgentChanges: Codable, Sendable {
    /// The version an agent saved, and who.
    package struct Saved: Codable, Sendable, Hashable {
        /// The version saved: an automation's hash, a digest of a connection's settings.
        package var version: String
        package var author: AgentChangeAuthor

        package init(version: String, author: AgentChangeAuthor) {
            self.version = version
            self.author = author
        }
    }

    package var version = 1
    /// By the automation's id in lowercase; one version each, the last one an agent saved.
    package var automations: [String: Saved] = [:]
    /// By the connection's name.
    package var connections: [String: Saved] = [:]

    package init() {}

    /// Notes that an agent saved version `hash` of the automation `id`.
    ///
    /// - Parameters:
    ///   - id: The automation.
    ///   - hash: The folder's hash after the save.
    ///   - author: The agent.
    ///   - known: The automations there are, so a gone one's note goes.
    package mutating func noteSave(
        ofAutomation id: UUID,
        hash: String,
        by author: AgentChangeAuthor,
        known: Set<UUID>
    ) {
        let kept = Set(known.map { $0.uuidString.lowercased() })
        automations = automations.filter { kept.contains($0.key) }
        automations[id.uuidString.lowercased()] = Saved(version: hash, author: author)
    }

    /// Returns who saved each of the versions, for those an agent saved as they are.
    ///
    /// - Parameter versions: The hash of each automation.
    /// - Returns: The authors, by automation.
    package func authors(ofAutomations versions: [UUID: String]) -> [UUID: AgentChangeAuthor] {
        versions.reduce(into: [:]) { authors, version in
            guard let note = automations[version.key.uuidString.lowercased()], note.version == version.value else {
                return
            }
            authors[version.key] = note.author
        }
    }
}
