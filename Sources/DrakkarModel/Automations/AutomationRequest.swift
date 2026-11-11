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

        /// Whether the background program takes it; the app takes the rest.
        package var isForBackgroundProgram: Bool {
            switch self {
            case .runNow, .stop, .stopAll, .answer: true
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
