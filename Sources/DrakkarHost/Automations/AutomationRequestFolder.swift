import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The folder of requests, `automation-requests/`, read by whoever takes them.
///
/// Requests are not trusted: anything with a shell can write that folder. Whoever takes one checks it first.
struct AutomationRequestFolder: Sendable {
    /// The most bytes of one request: a prompt fits, a flood does not.
    private static let byteLimit = 256 * 1024
    /// The most requests looked at in one pass, so a flood cannot hold a pass up.
    private static let passLimit = 200

    /// The folder, for watching.
    let url: URL
    let log: any HostLog

    init(places: AutomationPlaces, log: any HostLog) {
        url = places.requests
        self.log = log
    }

    /// Writes a request in one step.
    ///
    /// - Parameters:
    ///   - action: What is asked.
    ///   - now: The current moment.
    /// - Returns: The request.
    /// - Throws: `AutomationStoreError.writeFailed`.
    @discardableResult
    func submit(_ action: AutomationRequest.Action, now: Date) throws(AutomationStoreError) -> AutomationRequest {
        let request = AutomationRequest(createdAt: now, action: action)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = file(of: request.id)
        let data: Data
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            data = try encoder.encode(request)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: FileFailure.text(of: error))
        }
        try AutomationDisk.write(data, to: file, mode: 0o600)
        return request
    }

    /// Returns the requests that can be read, oldest first; what cannot be one is removed for good.
    func pending() -> [AutomationRequest] {
        // A dot starts a write that has not finished.
        let names = AutomationDisk.names(in: url).filter { !$0.hasPrefix(".") }.sorted().prefix(Self.passLimit)
        return names.compactMap(read).sorted { $0.createdAt < $1.createdAt }
    }

    /// Removes a request that was taken.
    func remove(_ request: AutomationRequest) {
        unlink(file(of: request.id).path(percentEncoded: false))
    }

    private func read(name: String) -> AutomationRequest? {
        let path = url.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = AutomationDisk.readRegularFile(atPath: path, limit: Self.byteLimit),
            let request = try? decoder.decode(AutomationRequest.self, from: data),
            name == file(of: request.id).lastPathComponent
        else {
            log.info("An unreadable automation request was removed")
            unlink(path)
            return nil
        }
        return request
    }

    private func file(of id: UUID) -> URL {
        url.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory)
    }
}

/// Checks a request to start a task, for the window's side and for the tool that writes it.
struct AutomationTaskChecker: Sendable {
    /// How long after its run ended a request still counts: the tool may be the run's last step, and the window it
    /// wakes needs time to start.
    static let graceAfterRun: TimeInterval = 300

    let catalog: any AutomationCatalog
    let runs: AutomationRunStore

    /// Checks `request`: the run lives, its automation is allowed as it is on disk and has the tool on.
    ///
    /// - Parameters:
    ///   - request: The request, from a file anyone with a shell can write.
    ///   - projects: Drakkar's list of projects, for an automation with no project of its own.
    ///   - canCreateWorkspaces: The setting that lets agents create workspaces.
    ///   - now: The current moment.
    /// - Returns: Whether it may start.
    func check(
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
            return Self.checkAllowed(request, of: automation, projects: projects)
        }
    }

    /// Checks a request of an automation that may run: its tool is on, and it knows its project.
    private static func checkAllowed(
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

/// The mode file: the user's choice, read afresh at every use.
struct AutomationModeStore: Sendable {
    let file: AutomationStateFile<AutomationModeContents>

    init(places: AutomationPlaces) {
        file = places.mode
    }

    /// The mode; a missing or unreadable file gives the default.
    func read() -> AutomationRunMode {
        file.read().mode
    }

    /// Saves the mode the user chose.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func write(_ mode: AutomationRunMode) throws(AutomationStoreError) {
        try file.update { $0.mode = mode }
    }
}

/// Which version of each automation the user was already told changed.
///
/// The scheduler writes its own file and banners only while no window is there; the window's side writes its own and
/// tells while it is there.
struct AutomationChangeLog: Sendable {
    private let program: AutomationStateFile<AutomationChangeNotices>
    private let app: AutomationStateFile<AutomationChangeNotices>

    init(places: AutomationPlaces) {
        program = places.changeNotices
        app = places.appChangeNotices
    }

    /// Whether the window told of `hash` of the automation.
    func toldByApp(_ id: UUID, hash: String) -> Bool {
        app.read()[id] == hash
    }

    /// Whether the scheduler, which banners only while no window is there, took note of `hash` of the automation.
    func toldByProgram(_ id: UUID, hash: String) -> Bool {
        program.read()[id] == hash
    }

    /// Notes that the window told of `hash` of the automation.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func noteToldByApp(_ id: UUID, hash: String) throws(AutomationStoreError) {
        try app.update { $0[id] = hash }
    }
}

/// ``AutomationScheduleStore`` on `automation-schedule.json`, the one file the scheduler writes.
actor FileAutomationScheduleStore: AutomationScheduleStore {
    private let file: AutomationStateFile<AutomationScheduleTimes>

    init(places: AutomationPlaces) {
        file = places.schedule
    }

    func since(of id: UUID, now: Date) throws(AutomationStoreError) -> Date {
        if let since = file.read()[id].since { return since }
        try file.update { $0[id].since = now }
        return now
    }

    func recordRun(of id: UUID, at date: Date) throws(AutomationStoreError) {
        try file.update {
            $0[id].lastRun = date
            $0[id].since = date
        }
    }

    func recordMissed(of id: UUID, firing: Date) throws(AutomationStoreError) {
        try file.update { $0[id].since = firing }
    }
}
