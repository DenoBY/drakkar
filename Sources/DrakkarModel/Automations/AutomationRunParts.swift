#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a run of an automation can't take a connection, in words for the person.
package struct AutomationConnectionRefusal: Error, Sendable, Hashable, CustomStringConvertible {
    package var description: String

    package init(_ description: String) {
        self.description = description
    }
}

/// The secrets of `secret_from` a script of a run gets, and the SSH connections it reaches through `ssh`.
///
/// It prints and reflects nothing but the names.
package struct AutomationScriptSecrets: Sendable, Hashable {
    /// The variables the script gets, by name: what goes to `ssh` stays with Drakkar.
    package var variables: [String: String]
    /// Every value of the connection, which the script's output must not show.
    package var hidden: [String]
    /// The SSH connection `secret_from` names, `nil` for another kind.
    package var sshName: String?

    package init(variables: [String: String], hidden: [String], sshName: String? = nil) {
        self.variables = variables
        self.hidden = hidden
        self.sshName = sshName
    }

    /// Returns `text` with each value hidden, for what the script printed.
    package func hiding(in text: String) -> String {
        // Longest first: a value inside another must not leave the rest of the longer one readable.
        hidden.filter { !$0.isEmpty }.sorted { $0.count > $1.count }.reduce(text) { $0.replacing($1, with: "••••") }
    }
}

extension AutomationScriptSecrets: CustomStringConvertible, CustomReflectable {
    package var description: String { "secrets: \(variables.keys.sorted().joined(separator: ", "))" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The connections a machine's automations reach, and their secrets, as the machine keeps them: this Mac's Keychain,
/// or a server's copy of the Mac's connections.
package protocol AutomationConnectionSource: Sendable {
    /// Whether the automation stands without a run: a connection it names is gone, or bound to another project.
    ///
    /// Settings › Automations says why, so its firings skip without a record each.
    func stands(_ automation: Automation) async -> Bool

    /// Refuses a run that takes a connection of a folder bound to another project: nothing of it starts.
    ///
    /// - Throws: ``AutomationConnectionRefusal`` for the first such connection.
    func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal)

    /// The tools the run's agent has: Drakkar's own Inbox tools and those the automation turned on.
    func tools(of automation: Automation) async -> [AgentHeadlessTool]

    /// The servers the run's agent gets: Drakkar's own for this run and the connections it has tools of.
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - run: The run whose results Drakkar's own server takes.
    /// - Returns: The servers.
    /// - Throws: ``AutomationConnectionRefusal`` for the first connection that can't be used.
    func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal) -> [AgentMCPServer]

    /// The connections allowed for every automation that this one did not turn on as tools, plain secrets left out:
    /// the run's agent is told their names, so it can say what it missed.
    func turnedOff(for automation: Automation) async -> [String]

    /// The secrets of `secret_from` for a script, `nil` when the automation names none.
    ///
    /// - Throws: ``AutomationConnectionRefusal`` when the connection or its secrets can't be had.
    func scriptSecrets(of automation: Automation) async throws(AutomationConnectionRefusal) -> AutomationScriptSecrets?

    /// The SSH connections turned on for the automation as tools, which its scripts reach through `ssh`.
    func sshNames(of automation: Automation) async -> [String]

    /// Writes the `ssh` a script of the run calls the connections `names` by, into `folder`.
    ///
    /// - Throws: When it can't be written.
    func writeSSHCommand(for names: [String], in folder: URL) throws

    /// Removes what calls to connections left after a crash, older than `moment`.
    func removeLeftovers(olderThan moment: Date)
}

/// A banner a machine's scheduler posts for the user while no window is there to tell them.
package struct AutomationBanner: Sendable, Hashable {
    /// Which of the user's switches for banners it goes by.
    package enum Category: Sendable, Hashable {
        /// A run finished, well or not.
        case finished
        /// It waits for the user: a question, or a change that waits for Allow.
        case needsYou
    }

    package var category: Category
    package var title: String
    package var body: String
    /// The Inbox item or the automation it tells of, which a click opens.
    package var notice: UUID

    package init(category: Category, title: String, body: String, notice: UUID) {
        self.category = category
        self.title = title
        self.body = body
        self.notice = notice
    }
}
