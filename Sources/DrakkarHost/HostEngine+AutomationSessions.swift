import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What `Continue in terminal` of an Inbox item of this machine goes on with: the session of the item's run, in the
/// automation's folder, with what that run had.
struct AutomationSessionLaunch: Sendable, Hashable {
    /// The automation's folder, where the session ran.
    var folder: String
    /// The project the automation reads, `nil` for none.
    var project: String?
    var tools: [AgentHeadlessTool]
    /// Its files: the MCP config of its servers and the plugin of its skills.
    var files: AgentSessionFiles
    var model: String?
    /// The plain secrets turned on for it, by variable, as its run had them.
    var secrets: [String: String] = [:]
}

extension AgentRunProfile {
    /// True for a start that belongs to no project: a clean one, or a session of an automation.
    package var isOutsideProjects: Bool {
        switch self {
        case .clean, .automationSession: true
        case .regular: false
        }
    }
}

extension HostEngine {
    /// The folder of the files of the session of an Inbox item, by the pane's agent: they go once the client forgets
    /// it, and what they hold can be secret.
    nonisolated static func automationSessionFiles(in parts: AutomationRunnerParts, agent: UUID) -> URL {
        parts.folder.appending(path: "automation-sessions", directoryHint: .isDirectory)
            .appending(path: agent.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// What the session of the Inbox item `id` goes on with, checked right before it starts: the item is this machine's,
    /// the session is its run's and no run holds it, the automation runs the version the user allowed.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - start: What the client asked to start: the item's session, resumed.
    ///   - agentID: The pane's agent, whose files they are.
    /// - Returns: What the terminal starts with; its files are written.
    /// - Throws: `refused(.notOnThisMachine)` on a host without automations, `notFound` for an item not here,
    ///   `automation(.refused)` with the reason when it may not go on.
    func automationSession(
        item id: UUID,
        start: AgentSessionStart,
        agentID: String
    ) async throws(HostError) -> AutomationSessionLaunch {
        guard let parts = tools.automations.parts else { throw .refused(.notOnThisMachine) }
        // The agent's id names a folder: only an id, never a path.
        guard let agent = UUID(uuidString: agentID) else {
            throw Self.sessionRefusal(.unusableID)
        }
        let item = try Self.freeSession(of: id, start: start, parts: parts)
        let store = parts.store()
        guard let entry = await store.list().first(where: { $0.automation?.id == item.automationID }) else {
            throw Self.sessionRefusal(.automationGone(item.automationName))
        }
        let automation: Automation
        let folder: URL
        switch await store.check(item.automationID, inFolder: entry.slug) {
        case .ready(let ready, let readyFolder, _):
            automation = ready
            folder = readyFolder
        case .waitsForAllow:
            throw Self.sessionRefusal(.waitsForAllow(automation: entry.displayName))
        case .refused(let reason):
            throw Self.sessionRefusal(reason)
        }
        // Only an agent the host has an adapter of writes the files its session goes on with.
        guard let adapter = adapters[automation.agent] else {
            throw Self.sessionRefusal(.noAdapter(agent: automation.agent.name))
        }
        let servers: [AgentMCPServer]
        let secrets: AutomationScriptSecrets
        do throws(AutomationConnectionRefusal) {
            servers = try await parts.connections.servers(of: automation, run: item.runID ?? id)
            secrets = try await parts.connections.secrets(of: automation)
        } catch {
            throw Self.sessionRefusal(ErrorText.of(error))
        }
        let written: (folder: String, files: AgentSessionFiles)
        do throws(AgentHeadlessRefusal) {
            written = try adapter.writeAutomationSessionFiles(
                servers: servers,
                automation: folder,
                model: automation.model,
                into: Self.automationSessionFiles(in: parts, agent: agent)
            )
        } catch {
            throw Self.sessionRefusal(ErrorText.of(error))
        }
        return AutomationSessionLaunch(
            folder: written.folder,
            project: automation.projectPath,
            tools: await parts.connections.tools(of: automation),
            files: written.files,
            model: automation.model,
            secrets: secrets.variables
        )
    }

    /// How long the files of a session of an Inbox item stay after a crash or a restart of the daemon left them: no
    /// session started from them needs them after its start, and they can be secret.
    static let automationSessionFilesLifetime: TimeInterval = 24 * 3600

    /// Removes the files of sessions of Inbox items older than ``automationSessionFilesLifetime``: a daemon that
    /// restarted no longer knows the panes whose `agent.forget` would remove them.
    nonisolated func removeLeftAutomationSessionFiles(of parts: AutomationRunnerParts?, now: Date = Date()) {
        guard let parts else { return }
        let root = parts.folder.appending(path: "automation-sessions", directoryHint: .isDirectory)
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? [] {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            let date = try? manager.attributesOfItem(atPath: folder.path(percentEncoded: false))[.modificationDate]
            guard let date = date as? Date, now.timeIntervalSince(date) > Self.automationSessionFilesLifetime else {
                continue
            }
            try? manager.removeItem(at: folder)
        }
    }

    /// Removes the files of the session of an Inbox item the pane of `agentID` had, once the client forgot it.
    nonisolated func removeAutomationSessionFiles(ofAgent agentID: String, of parts: AutomationRunnerParts?) {
        guard let parts, let agent = UUID(uuidString: agentID) else { return }
        try? FileManager.default.removeItem(at: Self.automationSessionFiles(in: parts, agent: agent))
    }

    /// The item `id` whose session `start` resumes, when nothing else holds that session: a run, or an answer on
    /// its way to the agent.
    private static func freeSession(
        of id: UUID,
        start: AgentSessionStart,
        parts: AutomationRunnerParts
    ) throws(HostError) -> InboxItem {
        let places = parts.places
        guard let item = InboxFolder(places: places).item(id) else { throw .notFound }
        let runs = AutomationRunStore(places: places, log: parts.log)
        let session = item.sessionID ?? item.runID.flatMap { runs.find($0)?.sessionID }
        guard case .resume(let asked) = start, let session, asked == session else {
            throw sessionRefusal(.noSession)
        }
        let answers = AutomationRequestFolder(places: places, log: parts.log).pending { request in
            if case .answer(id, _) = request.action { true } else { false }
        }
        let facts = InboxResumeFacts(
            session: session,
            isInUse: runs.holdsSession(run: item.runID, session: session) && parts.schedulerIsAlive(),
            hasWaitingAnswer: !answers.isEmpty
        )
        do throws(InboxResumeRefusal) {
            _ = try facts.freeSession(of: item.automationName)
        } catch {
            throw sessionRefusal(error)
        }
        return item
    }

    private static func sessionRefusal(_ refusal: InboxResumeRefusal) -> HostError {
        sessionRefusal(refusal.sentence)
    }

    private static func sessionRefusal(_ reason: String) -> HostError {
        .automation(.refused(reason: reason))
    }
}
