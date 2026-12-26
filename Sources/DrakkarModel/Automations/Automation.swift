#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An automation's settings: what `automation.json` holds.
///
/// The folder around the file holds `PROMPT.md`, skills and scripts; whether it is checked and allowed
/// is kept on this Mac, outside the folder.
package struct Automation: Sendable, Hashable, Codable {
    /// How many hours a missed firing may still run when nothing else was chosen.
    package static let defaultMissedWithinHours = 12
    /// How many of its tasks run at once when nothing else was chosen.
    package static let defaultTasksAtOnce = 3
    /// The choices of ``tasksAtOnce``.
    package static let tasksAtOnceRange = 1...10
    /// The name of the settings file in the folder.
    package static let fileName = "automation.json"
    /// The name of the file in the folder that holds what the agent is told.
    package static let promptFileName = "PROMPT.md"

    package var id: UUID
    package var name: String
    /// Root folder of the one project the agent works with, `nil` for none.
    package var projectPath: String?
    package var schedule: AutomationSchedule
    /// How long after a firing it may still run, in hours.
    package var missedWithinHours: Int
    /// Script run before the agent, by its path in the folder.
    package var runFirst: String?
    /// Script run after the agent, by its path in the folder.
    package var runAfter: String?
    package var showInInbox: AutomationInboxRule
    package var agent: AgentKind
    /// The model's name for the agent, `nil` for the agent's default.
    package var model: String?
    /// The tools turned on, as ``AutomationToolName`` reads them, such as `bash(git log)`, `logs.search` or
    /// `secret(DEPLOY_TOKEN)`.
    package var tools: [String]
    /// How many tasks it started run at once; the others wait in the Inbox.
    package var tasksAtOnce: Int

    package init(
        id: UUID,
        name: String,
        projectPath: String? = nil,
        schedule: AutomationSchedule = .manual,
        missedWithinHours: Int = Automation.defaultMissedWithinHours,
        runFirst: String? = nil,
        runAfter: String? = nil,
        showInInbox: AutomationInboxRule = .whenSomethingToDo,
        // swiftlint:disable:next default_agent_fallback - a file without the key names no agent
        agent: AgentKind = .impliedAgent,
        model: String? = nil,
        tools: [String] = [],
        tasksAtOnce: Int = Automation.defaultTasksAtOnce
    ) {
        self.id = id
        self.name = name
        self.projectPath = projectPath
        self.schedule = schedule
        self.missedWithinHours = missedWithinHours
        self.runFirst = runFirst
        self.runAfter = runAfter
        self.showInInbox = showInInbox
        self.agent = agent
        self.model = model
        self.tools = tools
        self.tasksAtOnce = tasksAtOnce
    }

    /// True when its agent may run commands, `bash` or `bash(<command>)`: its runs need a sandbox.
    package var runsCommands: Bool {
        // A command's name holds no connection's folder: the folders matter only to MCP tools.
        tools.contains { AgentHeadlessTool(name: $0, folders: [])?.runsCommands == true }
    }

    /// Its settings for a session `agent` began: the session stays with that agent when the automation has another now.
    ///
    /// An agent that never closes the network to commands gets none while the automation keeps it closed.
    package func continued(by agent: AgentKind) -> Automation {
        guard agent != self.agent else { return self }
        var continued = self
        continued.agent = agent
        continued.model = nil
        let closesNetwork = { (kind: AgentKind) in kind.definition?.automationTools.contains(.network) == true }
        if closesNetwork(self.agent), !reachesNetwork, !closesNetwork(agent) {
            continued.tools.removeAll { AgentHeadlessTool(name: $0, folders: [])?.runsCommands == true }
        }
        return continued
    }

    /// True when commands of its agent may reach the network; only an agent that closes it to them asks.
    package var reachesNetwork: Bool { tools.contains(AutomationToolName.networkName) }

    /// How long after a firing it may still run.
    package var missedWindow: Duration {
        .seconds(missedWithinHours * 3600)
    }

    /// Says what the schedule asks for at `now`, with this automation's limit.
    ///
    /// See ``AutomationSchedule/firing(since:now:within:calendar:timeZone:)``.
    package func firing(since: Date, now: Date, calendar: Calendar, timeZone: any FiringZone) -> AutomationFiring {
        schedule.firing(since: since, now: now, within: missedWindow, calendar: calendar, timeZone: timeZone)
    }

    /// Why `path` cannot be `runFirst` or `runAfter`, `nil` when it can.
    ///
    /// A script must be inside the folder, outside `data/` and not a `.DS_Store`: Allow checks neither, so what
    /// runs from there would run unchecked. The names are compared without case, as on a default macOS volume.
    package static func scriptProblem(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let hasOddPart = parts.contains { ["", ".", ".."].contains($0) }
        let leavesFolder = path.hasPrefix("/") || path.hasPrefix("~") || hasOddPart
        if path.isEmpty || leavesFolder {
            return "must be a path inside the automation's folder"
        }
        if parts[0].lowercased() == AutomationHashParts.dataFolder {
            return "can't be in \(AutomationHashParts.dataFolder)/: Allow does not check that folder"
        }
        if parts.last?.lowercased() == ".ds_store" {
            return "can't be a .DS_Store file: Allow does not check it"
        }
        return nil
    }

    /// True when `path` is the automation's ``fileName``, compared without case as on a default macOS volume.
    package static func isSettingsFile(_ path: String) -> Bool {
        path.equalsIgnoringCase(fileName)
    }
}

/// When a run's result gets an Inbox item.
package enum AutomationInboxRule: String, Sendable, Hashable, Codable, CaseIterable {
    case always
    case whenSomethingToDo = "something_to_do"
    case never

    /// The name the interface gives it.
    package var title: String {
        switch self {
        case .always: "Always"
        case .whenSomethingToDo: "When there's something to do"
        case .never: "Never"
        }
    }

    /// Whether a finished run gets an Inbox item; a failure always does.
    ///
    /// - Parameters:
    ///   - failed: The run failed.
    ///   - agentReported: The agent called an Inbox tool, not only ended with text.
    /// - Returns: Whether to write the item.
    package func showsResult(failed: Bool, agentReported: Bool) -> Bool {
        if failed { return true }
        return switch self {
        case .always: true
        case .whenSomethingToDo: agentReported
        case .never: false
        }
    }
}
