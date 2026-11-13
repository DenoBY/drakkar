#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A task an automation's agent asks to start in a workspace of its own.
package struct AutomationTaskRequest: Sendable, Hashable, Codable {
    /// The run that asked.
    package var runID: UUID
    package var title: String
    /// What the workspace's agent is told to do.
    package var prompt: String
    /// The project's name, which an automation with no project of its own has to give.
    package var project: String?

    private enum CodingKeys: String, CodingKey {
        case runID = "run_id"
        case title, prompt, project
    }

    package init(runID: UUID, title: String, prompt: String, project: String? = nil) {
        self.runID = runID
        self.title = title
        self.prompt = prompt
        self.project = project
    }
}

/// A project of Drakkar's list, which an automation with no project of its own may start a task in.
package struct AutomationTaskProject: Sendable, Hashable {
    package var name: String
    /// The project's root folder.
    package var path: String

    package init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// One message between the app and the background program, a file in `automation-requests/`.
///
/// Requests are not trusted: anything with a shell can write that folder. Whoever takes one checks it first.
package struct AutomationRequest: Sendable, Hashable, Codable {
    /// What is asked.
    package enum Action: Sendable, Hashable, Codable {
        /// Start the automation now, schedule or not.
        case runNow(automationID: UUID)
        /// Stop this run and no other.
        case stop(runID: UUID)
        /// Stop every run.
        case stopAll
        /// The user picked this answer to a question in the Inbox.
        case answer(itemID: UUID, label: String)
        /// Start a task in a workspace; the app does it.
        case startTask(AutomationTaskRequest)
        /// The user clicked a banner the background program posted; the app shows the item.
        case showItem(UUID)
        /// An automation moved here from another machine: its schedule counts from what it counted from there.
        ///
        /// The schedule's file has one writer, the background program, so the move asks it.
        case adoptSchedule(automationID: UUID, lastRun: Date?, since: Date?)

        /// Whether the background program takes it; the app takes the rest.
        package var isForBackgroundProgram: Bool {
            switch self {
            case .runNow, .stop, .stopAll, .answer, .adoptSchedule: true
            case .startTask, .showItem: false
            }
        }
    }

    package var id: UUID
    package var createdAt: Date
    package var action: Action

    package init(id: UUID = UUID(), createdAt: Date, action: Action) {
        self.id = id
        self.createdAt = createdAt
        self.action = action
    }
}

/// What a check of a request to start a task says.
package enum AutomationTaskCheck: Sendable, Hashable {
    /// It may start, in `projectPath`.
    case accepted(automation: Automation, projectPath: String)
    case refused(reason: String)
}

/// Checks a request to start a task, for the app and for the tool that writes it.
package struct AutomationTaskChecker: Sendable {
    /// How long after its run ended a request still counts: the tool may be the run's last step, and the app it
    /// wakes needs time to start.
    package static let graceAfterRun: TimeInterval = 300

    private let catalog: any AutomationCatalog
    private let find: @Sendable (UUID) async -> AutomationRun?

    /// Creates a checker.
    ///
    /// - Parameters:
    ///   - catalog: The automations, with what each may run.
    ///   - find: Reads the record of a run, `nil` for one that is gone.
    package init(catalog: any AutomationCatalog, find: @escaping @Sendable (UUID) async -> AutomationRun?) {
        self.catalog = catalog
        self.find = find
    }

    /// Checks `request`: the run lives, its automation is allowed as it is on disk and has the tool on.
    ///
    /// - Parameters:
    ///   - request: The request, from a file anyone with a shell can write.
    ///   - projects: Drakkar's list of projects, for an automation with no project of its own.
    ///   - canCreateWorkspaces: The setting that lets agents create workspaces.
    ///   - now: The current moment.
    /// - Returns: Whether it may start.
    package func check(
        _ request: AutomationTaskRequest,
        projects: [AutomationTaskProject],
        canCreateWorkspaces: Bool,
        now: Date
    ) async -> AutomationTaskCheck {
        guard canCreateWorkspaces else {
            return .refused(reason: "Agents can't create workspaces: it's turned off in Settings.")
        }
        guard let run = await find(request.runID) else {
            return .refused(reason: "No run of an automation asked for this.")
        }
        if run.status != .running {
            let end = run.finishedAt ?? run.startedAt
            guard now.timeIntervalSince(end) <= Self.graceAfterRun else {
                return .refused(reason: "The run that asked for this has ended.")
            }
        }
        guard let entry = await catalog.list().first(where: { $0.automation?.id == run.automationID }) else {
            return .refused(reason: "The automation that asked for this is gone.")
        }
        switch await catalog.check(run.automationID, inFolder: entry.slug) {
        case .refused(let reason):
            return .refused(reason: reason)
        case .waitsForAllow:
            return .refused(reason: "\(entry.automation?.name ?? entry.slug) changed and waits for Allow.")
        case .ready(let automation, _, _):
            return checkAllowed(request, of: automation, projects: projects)
        }
    }

    /// Checks a request of an automation that may run: its tool is on, and it knows its project.
    private func checkAllowed(
        _ request: AutomationTaskRequest,
        of automation: Automation,
        projects: [AutomationTaskProject]
    ) -> AutomationTaskCheck {
        guard automation.tools.contains(AutomationInboxTools.startTaskName) else {
            return .refused(reason: "\(automation.name) doesn't have \(AutomationInboxTools.startTaskName) on.")
        }
        // An automation's own project wins over whatever the request names.
        if let projectPath = automation.projectPath {
            return .accepted(automation: automation, projectPath: projectPath)
        }
        guard let name = request.project else {
            return .refused(reason: "\(automation.name) has no project, and the task names none.")
        }
        let named = projects.filter { $0.name.equalsIgnoringCase(name) }
        guard named.count == 1 else {
            return .refused(
                reason: named.isEmpty
                    ? "Drakkar has no project named \(name)." : "More than one project is named \(name)."
            )
        }
        return .accepted(automation: automation, projectPath: named[0].path)
    }
}
