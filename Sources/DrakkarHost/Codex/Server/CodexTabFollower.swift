import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Drakkar asks a tab's server.
///
/// It starts, resumes and answers nothing: the window drives the agent. All it sets is what the tab was started with.
enum CodexRequest: Hashable, Sendable {
    case initialize
    case skills([String])
    case knownSkills(folder: String)
    case rights(CodexTabRights, thread: String)
    case hooks
    case models(after: String?)
    case loadedThreads
    case thread(String)
    case limits

    var method: String {
        switch self {
        case .initialize: "initialize"
        case .skills: "skills/extraRoots/set"
        case .knownSkills: "skills/list"
        case .rights: "thread/settings/update"
        case .hooks: "hooks/list"
        case .models: "model/list"
        case .loadedThreads: "thread/loaded/list"
        case .thread: "thread/read"
        case .limits: "account/rateLimits/read"
        }
    }

    var parameters: JSONValue {
        switch self {
        case .initialize:
            [
                "clientInfo": ["name": "drakkar", "version": "0"],
                "capabilities": ["experimentalApi": true],
            ]
        case .skills(let roots): ["extraRoots": .array(roots.map(JSONValue.string))]
        case .knownSkills(let folder): ["cwds": [.string(folder)]]
        case .rights(let rights, let thread): rights.settings(ofThread: thread)
        case .hooks: ["cwds": ["/"]]
        case .models(let cursor): ["cursor": cursor.map(JSONValue.string) ?? .null]
        case .loadedThreads, .limits: [:]
        case .thread(let id): ["threadId": .string(id)]
        }
    }
}

/// Follows one Codex tab by what its server tells every client, besides its hooks: which conversation the window shows,
/// when it waits for the user and goes on, the model and the limits.
///
/// The hooks tell the turns. A client that does not subscribe to a thread leaves the user's session as it is, so what
/// only subscribers hear is asked instead.
struct CodexTabFollower {
    enum Step: Sendable {
        case ask(CodexRequest)
        case tell(AgentLiveNews)
    }

    struct Tab: Sendable {
        var processID: Int32
        var flowSkills: [String] = []
        var folder = ""
        var projectSkills: CodexProjectSkills?
        /// How many hooks Codex was given, Drakkar's among them.
        var hooks = 0
        /// The options of its server besides Drakkar's.
        var options: [String] = []
        var refusals: [FlowRefusal] = []
    }

    private let pane: String
    private let told: CodexTold
    private let context: (URL) -> CodexContext
    private var tab = Tab(processID: 0)
    private var session: Thread?
    private var rights: CodexTabRights?
    private var usage = AgentUsage()
    private var model: String?
    private var modelNames: [String: String] = [:]
    private var sessionFile: URL?
    private var waitingSubagents: Set<String> = []
    /// The turn failed, and whether at a usage limit is being asked.
    private var isFailing = false

    init(
        pane: String,
        told: CodexTold,
        context: @escaping (URL) -> CodexContext = CodexFolders.context
    ) {
        self.pane = pane
        self.told = told
        self.context = context
    }

    mutating func connect(to tab: Tab) -> [Step] {
        // A tab connected again tells what it started with, while its flow may have changed since.
        let isFirst = self.tab.processID == 0
        self.tab = tab
        if session == nil { rights = CodexTabRights(options: tab.options) }
        var setup: [CodexRequest] = tab.flowSkills.isEmpty ? [] : [.skills(tab.flowSkills)]
        if tab.projectSkills != nil { setup.append(.knownSkills(folder: tab.folder)) }
        if let rights, let session { setup.append(.rights(rights, thread: session.id)) }
        let refusals = isFirst ? [Step.tell(.notice(.flowRefusals(agentID: pane, tab.refusals)))] : []
        return refusals + (setup + [.hooks, .models(after: nil), .loadedThreads, .limits]).map(Step.ask)
    }

    // MARK: - What the server tells

    mutating func take(notification method: String, _ parameters: JSONValue, at now: Date) -> [Step] {
        switch method {
        case "thread/started":
            guard let thread = Thread(parameters["thread"]), thread.isConversation else { return [] }
            return show(thread, reason: session == nil ? .startup : .clear, at: now)
        case "thread/status/changed":
            guard let id = parameters["threadId"]?.stringValue, let status = Status(parameters["status"]) else {
                return []
            }
            return take(status, of: id, at: now)
        case "account/rateLimits/updated":
            takeLimits(parameters["rateLimits"])
            return tellUsage()
        default:
            return []
        }
    }

    /// Takes the answer to a request, `nil` for one the server refused.
    mutating func take(_ answer: JSONValue?, to request: CodexRequest, at now: Date) -> [Step] {
        switch request {
        case .initialize, .skills:
            return []
        case .knownSkills:
            return give(tab.projectSkills, besides: answer)
        case .rights:
            if answer != nil { rights = nil }
            return []
        case .hooks:
            let caution = trustsHooks(answer) ? AgentCaution(refusals: tab.refusals) : .hooksRefused
            return [.tell(.notice(.caution(agentID: pane, caution)))]
        case .models:
            return takeModelNames(answer)
        case .loadedThreads:
            return (answer?["data"]?.arrayValue ?? []).compactMap(\.stringValue).map { .ask(.thread($0)) }
        case .thread:
            guard let thread = Thread(answer?["thread"]), thread.isConversation else { return [] }
            return take(thread, at: now)
        case .limits:
            takeLimits(answer?["rateLimits"])
            return tellUsage() + (isFailing ? tellFailure(reached: answer?["rateLimits"], at: now) : [])
        }
    }

    private mutating func take(_ thread: Thread, at now: Date) -> [Step] {
        if thread.id == session?.id {
            session = thread
            noteModel(of: thread)
            noteContext()
            return tellUsage()
        }
        // A conversation the window went back to is older than the one it left, and works.
        let isShown = session.map { thread.createdAt > $0.createdAt || thread.status.isActive } ?? true
        guard isShown else { return [] }
        let shown = show(thread, reason: session == nil ? .startup : .resume, at: now)
        return shown + take(thread.status, of: thread.id, at: now)
    }

    private mutating func show(_ thread: Thread, reason: SessionStartReason, at now: Date) -> [Step] {
        session = thread
        waitingSubagents = []
        isFailing = false
        sessionFile = nil
        noteModel(of: thread)
        noteContext()
        let isFirst = reason == .startup
        let own = isFirst ? rights.map { [Step.ask(.rights($0, thread: thread.id))] } ?? [] : []
        if !isFirst { rights = nil }
        return own + [event(.sessionStarted(reason: reason, title: nil), at: now)].compactMap(\.self) + tellUsage()
    }

    private func give(_ skills: CodexProjectSkills?, besides answer: JSONValue?) -> [Step] {
        let known = (answer?["data"]?.arrayValue ?? []).flatMap { $0["skills"]?.arrayValue ?? [] }.compactMap { skill in
            skill["name"]?.stringValue.flatMap { name in
                skill["path"]?.stringValue.map { CodexProjectSkills.KnownToCodex(name: name, file: $0) }
            }
        }
        guard answer != nil, let roots = skills?.roots(besides: known), !roots.isEmpty else { return [] }
        return [.ask(.skills(tab.flowSkills + roots))]
    }

    // MARK: - Status

    private mutating func take(_ status: Status, of id: String, at now: Date) -> [Step] {
        // A resumed conversation is not announced: its status is the first word of it.
        guard let session else { return [.ask(.thread(id))] }
        guard id == session.id else {
            if told.parent(ofThread: id) == session.id { return take(status, ofSubagent: id, at: now) }
            return status.isActive ? [.ask(.thread(id))] : []
        }
        switch status {
        case .waiting:
            return [event(.needsUser(activity: nil, ask: told.ask(ofThread: id)), at: now)].compactMap(\.self)
        case .active:
            return [presence(.busy, at: now)].compactMap(\.self)
        case .idle:
            let idle = told.question(ofSession: id) == nil ? presence(.idle, at: now) : nil
            return [idle].compactMap(\.self) + [.ask(.thread(id)), .ask(.limits)]
        case .failed:
            isFailing = true
            return [.ask(.limits)]
        case .other:
            return []
        }
    }

    private mutating func take(_ status: Status, ofSubagent id: String, at now: Date) -> [Step] {
        let kind: AgentEvent.Kind
        if status == .waiting {
            waitingSubagents.insert(id)
            kind = .needsUser(activity: nil, ask: told.ask(ofThread: id))
        } else {
            guard waitingSubagents.remove(id) != nil else { return [] }
            kind = .working(activity: nil)
        }
        return [event(kind, of: id, at: now)].compactMap(\.self)
    }

    private mutating func tellFailure(reached limits: JSONValue?, at now: Date) -> [Step] {
        isFailing = false
        let why = session.flatMap { told.failure(ofSession: $0.id) }
        let isAtLimit =
            limits?["rateLimitReachedType"]?.stringValue != nil
            || [usage.fiveHour, usage.week].contains { ($0?.percent ?? 0) >= 100 }
            || why?.contains("usage limit") == true
        let kind: AgentEvent.Kind =
            isAtLimit
            ? .limitReached(lastMessage: why, work: nil)
            : .turnFailed(
                error: why ?? "Codex could not finish its turn.",
                details: nil,
                lastMessage: nil,
                work: nil,
                signedOut: why.flatMap { CodexRunFailure($0) } == CodexRunFailure.notSignedIn ? true : nil
            )
        return [event(kind, at: now)].compactMap(\.self)
    }

    // MARK: - Hooks

    /// Whether every hook the tab gave runs: Codex skips one it does not trust, and the tab would show no status.
    private func trustsHooks(_ answer: JSONValue?) -> Bool {
        let hooks = (answer?["data"]?.arrayValue ?? []).flatMap { $0["hooks"]?.arrayValue ?? [] }
        let trusted = hooks.filter {
            $0["key"]?.stringValue?.hasPrefix("/<session-flags>/") == true
                && $0["trustStatus"]?.stringValue == "trusted"
        }
        return trusted.count >= max(CodexServerOptions.events.count, tab.hooks)
    }

    // MARK: - Model, context and limits

    private mutating func noteModel(of thread: Thread) {
        usage.sessionID = thread.id
        model = thread.model ?? told.model(ofSession: thread.id)
        nameModel()
        usage.effort = thread.effort
        sessionFile = thread.file ?? sessionFile
    }

    private mutating func nameModel() {
        usage.model = model.map { modelNames[$0] ?? $0 }
    }

    private mutating func takeModelNames(_ page: JSONValue?) -> [Step] {
        for row in page?["data"]?.arrayValue ?? [] {
            guard let id = row["model"]?.stringValue else { continue }
            modelNames[id] = row["displayName"]?.stringValue
        }
        if let next = page?["nextCursor"]?.stringValue { return [.ask(.models(after: next))] }
        nameModel()
        return tellUsage()
    }

    mutating func takeToldContext() -> [Step] {
        guard let session, let tokens = told.contextTokens(ofSession: session.id) else { return [] }
        noteContext(taking: tokens)
        return tellUsage()
    }

    private mutating func noteContext(taking tokens: Int? = nil) {
        var written = sessionFile.map(context) ?? CodexContext()
        written.usedTokens = tokens ?? written.usedTokens
        usage.context = written.usage
    }

    private mutating func takeLimits(_ limits: JSONValue?) {
        guard let limits else { return }
        let windows = ["primary", "secondary"].compactMap { limits[$0] }.compactMap { window in
            window["usedPercent"]?.doubleValue.map { percent in
                (
                    minutes: window["windowDurationMins"]?.doubleValue ?? 0,
                    limit: AgentUsage.Limit(
                        percent: Int(percent.rounded()),
                        resetsAt: window["resetsAt"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
                    )
                )
            }
        }
        // Codex has daily, monthly and annual windows too, which these two names would misstate.
        usage.fiveHour = windows.first { Self.isWindow($0.minutes, ofHours: 5) }?.limit
        usage.week = windows.first { Self.isWindow($0.minutes, ofHours: 7 * 24) }?.limit
    }

    /// Codex names a window by its length within 5% of it.
    private static func isWindow(_ minutes: Double, ofHours hours: Double) -> Bool {
        abs(minutes - hours * 60) <= hours * 60 * 0.05
    }

    private func tellUsage() -> [Step] {
        session == nil ? [] : [.tell(.notice(.usage(agentID: pane, agent: .codex, usage)))]
    }

    // MARK: - News

    private func event(_ kind: AgentEvent.Kind, of subagent: String? = nil, at now: Date) -> Step? {
        guard let session else { return nil }
        let event = AgentEvent(
            agent: .codex,
            paneID: pane,
            sessionID: session.id,
            subagentID: subagent,
            receivedAt: now,
            kind: kind
        )
        return .tell(.notice(.event(event)))
    }

    private func presence(_ status: AgentPresence.Status, at now: Date) -> Step? {
        session.map {
            .tell(.running([AgentPresence(pid: tab.processID, sessionID: $0.id, status: status, statusUpdatedAt: now)]))
        }
    }
}

extension CodexTabFollower {
    private enum Status: Hashable, Sendable {
        case idle
        case active
        /// The window asks the user something.
        case waiting
        case failed
        case other

        init?(_ value: JSONValue?) {
            guard let type = value?["type"]?.stringValue else { return nil }
            switch type {
            case "idle": self = .idle
            case "active":
                let flags = (value?["activeFlags"]?.arrayValue ?? []).compactMap(\.stringValue)
                self = flags.contains { $0.hasPrefix("waitingOn") } ? .waiting : .active
            case "systemError": self = .failed
            default: self = .other
            }
        }

        var isActive: Bool { self == .active || self == .waiting }
    }

    private struct Thread: Sendable {
        var id: String
        /// False for Codex's own threads, such as the one that names a session, and for a subagent's.
        var isConversation: Bool
        var createdAt: Double
        var model: String?
        var effort: String?
        var status: Status
        var file: URL?

        init?(_ value: JSONValue?) {
            guard let value, let id = value["id"]?.stringValue, UUID(uuidString: id) != nil else { return nil }
            self.id = id
            isConversation = value["ephemeral"]?.boolValue != true && value["parentThreadId"]?.stringValue == nil
            createdAt = value["createdAt"]?.doubleValue ?? 0
            model = value["model"]?.stringValue
            effort = value["reasoningEffort"]?.stringValue
            status = Status(value["status"]) ?? .other
            file = value["path"]?.stringValue.map { URL(filePath: $0, directoryHint: .notDirectory) }
        }
    }
}
