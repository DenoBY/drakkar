import DrakkarModel
import Foundation
import os

private let requestLog = Logger(subsystem: "dev.drakkar", category: "automations")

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

/// The folder of requests, read by whoever takes them.
package struct AutomationRequestFolder: Sendable {
    /// The most bytes of one request: a prompt fits, a flood does not.
    private static let byteLimit = 256 * 1024
    /// The most requests looked at in one pass, so a flood cannot hold a pass up.
    private static let passLimit = 200

    /// The folder, for watching.
    package let url: URL

    /// Takes the folder in `folder`.
    package init(folder: AppSupportFolder) {
        url = AutomationPlaces(folder: folder).requests
    }

    /// Writes a request atomically.
    ///
    /// - Parameters:
    ///   - action: What is asked.
    ///   - now: The current moment.
    /// - Returns: The request.
    /// - Throws: `PersistenceError.writeFailed`.
    @discardableResult
    package func submit(_ action: AutomationRequest.Action, now: Date) throws(PersistenceError) -> AutomationRequest {
        let request = AutomationRequest(createdAt: now, action: action)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = file(of: request.id)
        do {
            try prepareFolder()
            try JSONFile.write(try encoder.encode(request), to: file, permissions: 0o600)
        } catch let error as PersistenceError {
            throw error
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        return request
    }

    /// Returns the requests that can be read, oldest first; what cannot be one is removed for good.
    package func pending() -> [AutomationRequest] {
        let path = url.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        // A dot starts an atomic write that has not finished.
        let requests = names.filter { !$0.hasPrefix(".") }.sorted().prefix(Self.passLimit).compactMap(read)
        return requests.sorted { $0.createdAt < $1.createdAt }
    }

    /// Removes a request that was taken.
    package func remove(_ request: AutomationRequest) {
        unlink(file(of: request.id).path(percentEncoded: false))
    }

    private func read(name: String) -> AutomationRequest? {
        let file = url.appending(path: name, directoryHint: .notDirectory)
        let path = file.path(percentEncoded: false)
        guard let data = Self.readRegularFile(atPath: path, limit: Self.byteLimit),
            let request = try? Self.decoder.decode(AutomationRequest.self, from: data),
            name == self.file(of: request.id).lastPathComponent
        else {
            requestLog.notice("An unreadable automation request was removed")
            unlink(path)
            return nil
        }
        return request
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Reads a file that is plain and small enough, following no link and waiting on no pipe.
    static func readRegularFile(atPath path: String, limit: Int) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
        return try? handle.readToEnd() ?? Data()
    }

    private func prepareFolder() throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func file(of id: UUID) -> URL {
        url.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory)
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
    private let runs: AutomationRunStore

    /// Creates a checker.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - catalog: The automations, with what each may run.
    package init(folder: AppSupportFolder, catalog: any AutomationCatalog) {
        runs = AutomationRunStore(folder: folder)
        self.catalog = catalog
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
        guard let run = runs.find(request.runID) else {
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
        let named = projects.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard named.count == 1 else {
            return .refused(
                reason: named.isEmpty
                    ? "Drakkar has no project named \(name)." : "More than one project is named \(name)."
            )
        }
        return .accepted(automation: automation, projectPath: named[0].path)
    }
}
