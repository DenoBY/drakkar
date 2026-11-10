import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What a terminal pane runs: a command line in a folder with extra environment.
package struct PaneCommand: Sendable, Hashable {
    /// Command line for the shell; `nil` starts the login shell.
    package var command: String?
    package var directory: URL
    package var environment: [String: String]

    package init(command: String?, directory: URL, environment: [String: String] = [:]) {
        self.command = command
        self.directory = directory
        self.environment = environment
    }
}

/// The size of a terminal in character cells, as the status bar shows it (`120×38`).
package struct TerminalGrid: Sendable, Hashable {
    package var columns: Int
    package var rows: Int

    package init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

/// An agent pane whose workspace was deleted, merged first or not: its agent ended, the last screen
/// stays until the tab is closed or the conversation resumes in another folder.
package struct PaneRetirement: Sendable, Hashable {
    /// The name of the deleted copy, `ring-buffer`.
    package var workspace: String
    /// Where its branch went before it was deleted; `nil` for a Delete without a merge.
    package var mergedInto: MergeTarget?
    package var date: Date
    /// The trash batch of the removal: its Undo, or its stop, gives back only the agents it retired.
    package var batch: UUID

    package init(workspace: String, mergedInto: MergeTarget?, date: Date, batch: UUID) {
        self.workspace = workspace
        self.mergedInto = mergedInto
        self.date = date
        self.batch = batch
    }

    /// `ring-buffer merged into main and deleted` or `docs-update deleted`, the strip's title.
    package var title: String { "\(workspace) \(note)" }

    /// `merged into main and deleted` or `deleted`, the tab's dot says it.
    package var note: String {
        mergedInto.map { "merged into \($0.name) and deleted" } ?? "deleted"
    }

    /// The word next to the dot: `merged` or `deleted`.
    package var word: String {
        mergedInto == nil ? "deleted" : "merged"
    }
}

/// Why an agent could not start in a pane: its program was not found.
package struct AgentMissing: Sendable, Hashable {
    /// The path from Settings when that one is wrong; `nil` when the lookup found nothing.
    package var configuredPath: String?
    /// How the program was looked up, such as `zsh -l -c 'command -v claude'`.
    package var lookup: String
}

/// One terminal pane: a shell or an agent, with what the app knows about it.
@Observable
package final class PaneModel: Identifiable {
    package let id: UUID
    package internal(set) var kind: AgentKind
    /// The folder the pane's program starts in; a retired agent's Resume moves it.
    package internal(set) var directory: URL
    /// The agent's turn as its events and the facts about it tell: its status, session and background work.
    ///
    /// Views follow the parts they show, each on its own (``mirrorTurn()``): the rest of the turn, such as the checks
    /// of its shells every few seconds, changes nothing they show.
    @ObservationIgnored var turn = AgentTurn() {
        didSet { mirrorTurn() }
    }
    private var shownStatus: AgentStatus = .idle
    private var shownIsStarting = false
    private var shownStartsWithPrompt = false
    private var shownIdleSettle: UUID?
    private var shownStatusDetail: String?
    private var shownAsk: AgentAsk?
    private var shownSessionID: String?
    private var shownExit: PaneExit?
    /// Title the session got from the user or the agent.
    package internal(set) var sessionTitle: String?
    /// What the agent last reported for the status line: context and limits; `nil` until its first update
    /// and after it ends.
    package internal(set) var usage: AgentUsage?
    /// Title the program set in the terminal.
    package var terminalTitle = "" {
        didSet {
            // An agent retitles itself as a resumed session loads, long after it starts; its hooks and its
            // exit tell when it works.
            guard terminalTitle != oldValue, kind == .shell else { return }
            let now = Date()
            // Titles a shell sets as it starts (its first prompt) come with the start, not with work in
            // it: a restored tab keeps the age it was saved with.
            guard let first = firstTitle, first.generation == generation else {
                firstTitle = (generation, now)
                return
            }
            if now.timeIntervalSince(first.date) > Self.startTitleWindow { lastActivity = now }
        }
    }
    /// The process the pane first saw a title from, and when.
    @ObservationIgnored var firstTitle: (generation: Int, date: Date)?
    /// How long after its first title a process is still starting.
    private static let startTitleWindow: TimeInterval = 2
    /// When the pane last did something; `nil` until then.
    ///
    /// An agent's status changed, a shell set a new title, or the agent exited. Welcome shows it as
    /// the tab's age.
    package internal(set) var lastActivity: Date?
    /// Columns and rows of the pane's terminal, once it is on screen.
    package var terminalGrid: TerminalGrid?
    /// What to run; `nil` while it is being prepared or when it cannot start.
    package internal(set) var command: PaneCommand?
    /// Changes every time a new process must start in the pane, such as after Restart.
    package internal(set) var generation = 0
    /// The agent start waiting for its host's answer; a later start replaces it, and the earlier answer is dropped.
    @ObservationIgnored var agentStartAttempt: UUID?
    /// Set when the agent's program was not found.
    package internal(set) var agentMissing: AgentMissing?
    /// When the terminal last refused to start in the pane; `nil` while it runs or has not tried yet.
    package internal(set) var startFailure: Date?
    /// Set once the pane's workspace was deleted: nothing runs or starts in its folder again, only Resume
    /// in another one.
    package internal(set) var retirement: PaneRetirement?
    /// True while an agent the user typed in the pane's shell reports to Drakkar: the pane
    /// shows an agent, but its process is still the shell.
    package internal(set) var isInShell = false
    /// The last session typed in the shell that ended; its late events must not bring it back.
    @ObservationIgnored var endedShellSession: String?
    /// True once the session has a transcript: a restart resumes it instead of starting anew.
    var hasTranscript = false
    /// The start that never ran because the agent could not be launched, such as a request with its
    /// prompt; Restart and choosing the agent's program run it instead of a blank session.
    @ObservationIgnored var unlaunchedStart: AgentStart?
    /// Set on an agent restored at launch until it first reports work: what a resumed session
    /// reports before that (a stop, a permission prompt) is old news, not something to notify.
    var isQuietAfterRestore = false
    /// The project's count of focus changes when the pane last got focus; 0 before the first.
    @ObservationIgnored var focusOrder = 0
    /// The pid of the pane's agent, once the agent's session registry lists its session.
    @ObservationIgnored var processID: Int32?
    /// How many of the workspaces the agent created are still being made ready or have a busy agent;
    /// ``AppStore/watchWorkspaceHolds()`` keeps it.
    package internal(set) var holdingWorkspaces = 0
    /// The workspaces that held the agent since ``holdingWorkspaces`` was last zero, by their keys in
    /// ``WorkspaceHolds``: only their failure makes its release an error.
    @ObservationIgnored var heldInWait: Set<String> = []
    /// Set when a workspace that held the agent after its end of turn failed while the agent still waited for its own
    /// background work: the end of its turn is an error then (``AppStore/endTurn(of:)``).
    @ObservationIgnored var childFailedInTurn = false
    /// Set when a workspace that held the agent in this turn ran into the usage limit, the latest of them: the end
    /// of its turn is at that limit then, unless one failed (``AppStore/endTurn(of:)``).
    @ObservationIgnored var childLimitInTurn: UsageLimit?
    /// When the user last prompted the agent; `nil` before the first prompt.
    @ObservationIgnored var userPromptedAt: Date?
    /// The names of the workspaces that hold the agent now, as Drakkar's tools give them; the close dialog
    /// names them.
    package internal(set) var holdingNames: [String] = []
    /// The answer that sent the agent's end of turn reports of its workspaces, while the agent is not woken
    /// with them yet: their release keeps it waiting meanwhile instead of done (``AppStore/watchWorkspaceHolds()``).
    package internal(set) var awaitedReportWake: UUID?
    /// True while the agent's end of turn waits for reports of the workspaces it created, or is about to after
    /// it: only then can their reports wake it, and only then, or while ``awaitedReportWake``, do they
    /// hold it.
    package internal(set) var reportWakeOpen = false
    /// Set when the wake ``awaitedReportWake`` waited for did not come, until the release it held back or the
    /// agent's next event: it waits until then, and that release ends its turn.
    @ObservationIgnored var reportWakeLapsed = false
    /// Set when the user prompts the agent while workspaces it created hold it, until that turn ends: its
    /// answer is news though they still hold it, unlike the turns their reports wake it for.
    @ObservationIgnored var answersUserWhileHeld = false
    /// Set when reports of the workspaces the agent created woke it, until that turn ends: its answer is seen by
    /// its ring, with no notice, as each workspace told of its own end.
    @ObservationIgnored var wokenByReports = false
    /// True when the agent ended a turn out of the user's sight since they last looked at its tab: a ring from
    /// then marks an answer to read, not only a wait that ended.
    @ObservationIgnored var answeredSinceSeen = false
    /// Sessions that carry the pane's id but are not its own, such as background copies its agent forked,
    /// from their start to their end: the copies their subagents work in stay.
    @ObservationIgnored var otherSessions: Set<String> = []

    /// Status from the agent's hooks; shells stay idle.
    package internal(set) var status: AgentStatus {
        get { shownStatus }
        set { if turn.status != newValue { turn.status = newValue } }
    }
    /// From launch until the agent's first hook event: the row says "starting".
    package internal(set) var isStarting: Bool {
        get { shownIsStarting }
        set { if turn.isStarting != newValue { turn.isStarting = newValue } }
    }
    /// True from a launch with its prompt already sent until the agent's first event after its session start.
    var startsWithPrompt: Bool {
        get { shownStartsWithPrompt }
        set { if turn.startsWithPrompt != newValue { turn.startsWithPrompt = newValue } }
    }
    /// Set for a moment after the registry made the agent idle, until its next event.
    var idleSettle: UUID? {
        get { shownIdleSettle }
        set { if turn.idleSettle != newValue { turn.idleSettle = newValue } }
    }
    /// The tool the agent waits on or runs, such as `Bash`.
    package internal(set) var statusDetail: String? {
        get { shownStatusDetail }
        set { if turn.statusDetail != newValue { turn.statusDetail = newValue } }
    }
    /// What the agent asks of the user while it needs them; `nil` when the event that asked did not tell.
    package internal(set) var ask: AgentAsk? {
        get { shownAsk }
        set { if turn.ask != newValue { turn.ask = newValue } }
    }
    /// The agent's session the pane runs.
    package internal(set) var sessionID: String? {
        get { shownSessionID }
        set { if turn.sessionID != newValue { turn.sessionID = newValue } }
    }
    /// Set after the agent process ended; its last screen stays visible.
    package internal(set) var exit: PaneExit? {
        get { shownExit }
        set { if turn.exit != newValue { turn.exit = newValue } }
    }
    /// When an agent event last set ``status``.
    var hookStatusDate: Date? { turn.hookStatusDate }
    /// The agent's subagents and other background tasks that run, and the subagent that asks.
    var subagents: AgentBackground {
        get { turn.background }
        set { if turn.background != newValue { turn.background = newValue } }
    }
    /// Set when the agent's own turn ended at the usage limit, until its status is reported: only that limit is
    /// notified, not one the workspaces it created brought it.
    var reachedLimit: Bool {
        get { turn.reachedLimit }
        set { if turn.reachedLimit != newValue { turn.reachedLimit = newValue } }
    }
    /// Set when the agent went idle because its usage limit started over, until its next event.
    var limitEnded: Bool { turn.limitEnded }
    /// How the agent's last turn ended: what a workspace it works in reports to the agent that created it.
    var lastTurnEnd: AgentTurnEnd? { turn.lastTurnEnd }
    /// The session the agent ended to go on in another one, which its next session start names.
    var leftSession: String? { turn.leftSession }

    /// Copies the parts of ``turn`` views show that changed into their own observed properties.
    private func mirrorTurn() {
        if shownStatus != turn.status { shownStatus = turn.status }
        if shownIsStarting != turn.isStarting { shownIsStarting = turn.isStarting }
        if shownStartsWithPrompt != turn.startsWithPrompt { shownStartsWithPrompt = turn.startsWithPrompt }
        if shownIdleSettle != turn.idleSettle { shownIdleSettle = turn.idleSettle }
        if shownStatusDetail != turn.statusDetail { shownStatusDetail = turn.statusDetail }
        if shownAsk != turn.ask { shownAsk = turn.ask }
        if shownSessionID != turn.sessionID { shownSessionID = turn.sessionID }
        if shownExit != turn.exit { shownExit = turn.exit }
    }

    package init(id: UUID = UUID(), kind: AgentKind, directory: URL) {
        self.id = id
        self.kind = kind
        self.directory = directory
    }

    /// Identifier sent back by the agent's hooks.
    package var agentID: String { id.uuidString.lowercased() }

    /// Status for dots and rollups: an agent whose terminal was refused is an error, a starting one
    /// counts as working, one whose turn is over waits for the workspaces it created that still work.
    ///
    /// Workspaces hold only an agent their reports can wake: one stopped mid-turn or relaunched since its last
    /// end of turn gets them at the end of its next turn instead.
    package var displayStatus: AgentStatus {
        ownDisplayStatus.holding(workspaces: wakesForReports ? holdingWorkspaces : 0)
    }

    /// True when reports of the workspaces the agent created can wake it, or are on their way to.
    var wakesForReports: Bool {
        reportWakeOpen || awaitedReportWake != nil || reportWakeLapsed
    }

    /// ``displayStatus`` before the workspaces the agent created hold it.
    var ownDisplayStatus: AgentStatus {
        // Not an error and nothing to wait for: an idle ring, outside the counters.
        if retirement != nil { return .idle }
        if agentMissing != nil { return .notFound }
        if isRefusedAgent { return .error }
        // Read through the observed parts, so a count that reads it follows them.
        _ = (status, isStarting, exit)
        return turn.ownStatus
    }

    /// True unless the terminal refused to start in the pane: such a pane runs nothing until Retry.
    package var isRunning: Bool { startFailure == nil }

    /// True for an agent pane whose terminal was refused: nothing runs there, though its task waits for Retry.
    private var isRefusedAgent: Bool { kind.isAgent && startFailure != nil }

    /// What the agent waits on or runs, after its status: what it asks while it needs the user, else
    /// the tool it runs or why its turn failed.
    package var activity: String? {
        displayStatus == .needsYou ? ask?.line : statusDetail
    }

    /// The word next to the dot.
    package var statusWord: String { statusParts.joined }

    /// ``statusWord`` apart: a tab's row shows the background work before the dot.
    package var statusParts: StatusWordParts {
        if let retirement { return StatusWordParts(word: retirement.word) }
        if agentMissing != nil { return displayStatus.wordParts }
        if isRefusedAgent { return StatusWordParts(word: "not started") }
        // "exited" whatever the code: the dot tells a clean exit from a failed one.
        if exit != nil { return status.wordParts }
        return isStarting ? StatusWordParts(word: "starting") : displayStatus.wordParts
    }

    /// What to save to start the pane again on the next launch.
    ///
    /// An agent typed in the shell comes back as Drakkar's own once it has a transcript to resume.
    var persistedState: PaneState {
        let saved = isInShell && !hasTranscript ? AgentKind.shell : kind
        let session = saved.isAgent && hasTranscript ? sessionID : nil
        return PaneState(kind: saved, directory: directory, sessionID: session, lastActivity: lastActivity)
    }

    /// True when `event` is of the pane's session, or starts the session its agent goes on in after a `/clear`,
    /// a resume or a compaction, or after it ended the pane's session for a fork of it (`/branch`).
    ///
    /// Another session can carry the pane's id, such as a background copy the agent forked: its events
    /// must not move the pane's status or session. A pane with no session yet takes any.
    func owns(_ event: AgentEvent) -> Bool {
        turn.owns(event)
    }

    /// Lets an event of an agent typed in the shell turn the pane into an agent pane until the session
    /// ends.
    ///
    /// - Returns: False when the event must not be applied: a shell pane got the end or a late
    ///   event of a session that is over, or the agent in the shell just ended.
    func admit(_ event: AgentEvent) -> Bool {
        if kind == .shell {
            guard !event.endsSession, event.sessionID != endedShellSession else { return false }
            kind = event.agent
            isInShell = true
            status = .idle
            sessionID = event.sessionID
            return true
        }
        // `/clear` and `/resume` end one session and start another in the same agent.
        guard isInShell, case .sessionEnded(let reason) = event.kind, !reason.agentGoesOn else {
            return true
        }
        endedShellSession = event.sessionID
        leaveShell()
        return false
    }

    /// The agent's process ended.
    func noteExit(code: Int32) {
        usage = nil
        turn.noteExit(code: code, now: Date())
        lastActivity = exit?.date
        reportWakeOpen = false
    }

    /// The agent typed in the shell is gone: the pane is a plain shell again.
    func leaveShell() {
        guard isInShell else { return }
        endedShellSession = sessionID
        isInShell = false
        kind = .shell
        turn.leaveShell()
        sessionTitle = nil
        usage = nil
        hasTranscript = false
        isQuietAfterRestore = false
    }

    /// The share of the context window in use, from the status line; `nil` until the agent reports one.
    package var contextPercent: Int? {
        kind.isAgent ? usage?.context?.percent : nil
    }

    /// Takes the status the agent reports for its process where its events say nothing
    /// (``AgentTurn/adopt(_:)``).
    func adopt(_ live: AgentPresence) {
        guard kind.isAgent else { return }
        turn.adopt(live)
    }
}

/// A status word split into the word itself and what runs in the background behind it.
nonisolated package struct StatusWordParts: Equatable, Sendable {
    /// `waiting`, `working`, `limit`.
    package var word: String
    /// When the status ends, `20:20` or `Mon 09:00`; `nil` when it does not tell.
    package var time: String?
    /// `1 agent · 1 shell`; `nil` when nothing runs in the background.
    package var background: String?

    /// The word with its time, `limit · 20:20`, without the background work; `nil` without a time.
    package var timedWord: String? {
        time.map { word + Self.separator + $0 }
    }

    /// The whole word: `waiting · 1 agent · 1 shell`, `limit · 20:20`.
    package var joined: String {
        ([word] + [time, background].compactMap(\.self)).joined(separator: Self.separator)
    }

    fileprivate static let separator = " · "

    init(word: String, time: String? = nil, background: String? = nil) {
        self.word = word
        self.time = time
        self.background = background
    }
}

nonisolated extension AgentStatus {
    /// The word next to the dot.
    package var word: String { wordParts.joined }

    /// ``word`` apart from when it ends and what the agent waits on.
    package var wordParts: StatusWordParts {
        wordParts(now: Date())
    }

    /// ``wordParts`` with a time when the status ends told against `now`.
    func wordParts(now: Date) -> StatusWordParts {
        if case .limit(let resetsAt?) = self {
            return StatusWordParts(word: plainWord, time: StatusLineRenderer.resetTime(resetsAt, now: now))
        }
        guard case .waiting(let agents, let tasks, let workspaces) = self else {
            return StatusWordParts(word: plainWord)
        }
        let counts =
            Self.count(agents, "agent") + tasks.kinds.flatMap { Self.count(tasks[$0], $0.noun) }
            + Self.count(workspaces, "workspace")
        return StatusWordParts(
            word: plainWord,
            background: counts.isEmpty ? nil : counts.joined(separator: StatusWordParts.separator)
        )
    }

    /// The word without what the agent waits on.
    private var plainWord: String {
        switch self {
        case .idle: "idle"
        case .working: "working"
        case .needsYou: "needs you"
        case .waiting: "waiting"
        case .done: "done"
        case .limit: "limit"
        case .error: "error"
        case .exited: "exited"
        case .notFound: "not found"
        case .stopped: "stopped"
        }
    }

    /// `["2 agents"]` for a count above zero, `[]` for none.
    private static func count(_ count: Int, _ noun: String) -> [String] {
        count == 0 ? [] : ["\(count) \(noun)\(count == 1 ? "" : "s")"]
    }

    /// True while the agent's turn is over and only workspaces it created still work.
    package var waitsOnlyForWorkspaces: Bool {
        if case .waiting(agents: 0, let tasks, let workspaces) = self { return tasks.isEmpty && workspaces > 0 }
        return false
    }

    /// The background tasks of an agent whose turn is over, when they are all it waits for: no subagent,
    /// no workspace; `nil` otherwise.
    var onlyBackgroundTasks: BackgroundTaskCounts? {
        guard case .waiting(agents: 0, let tasks, workspaces: 0) = self, !tasks.isEmpty else { return nil }
        return tasks
    }

    /// True when stopping the agent would interrupt work of its own.
    ///
    /// It is busy with more than the workspaces it created, which work in tabs of their own. Quit asks only
    /// then; closing its tab asks whenever it ``isBusy``.
    package var closingInterrupts: Bool {
        isBusy && !waitsOnlyForWorkspaces
    }

    /// The status of an agent that reports this one while `count` workspaces it created still work: an
    /// agent whose turn is over waits for them.
    func holding(workspaces count: Int) -> AgentStatus {
        guard count > 0 else { return self }
        switch self {
        case .done: return .waiting(agents: 0, workspaces: count)
        case .waiting(let agents, let tasks, _): return .waiting(agents: agents, tasks: tasks, workspaces: count)
        default: return self
        }
    }

    /// True for the red states: error, exited, not found.
    package var isFailure: Bool {
        rollupRank == AgentStatus.error.rollupRank
    }
}

/// A usage limit of the user's subscription that an agent ran into.
struct UsageLimit: Equatable {
    /// When it starts over; `nil` when unknown.
    var resetsAt: Date?

    /// The limit of `pane`, `nil` unless its agent is at one.
    init?(of pane: PaneModel) {
        guard case .limit(let resetsAt) = pane.ownDisplayStatus else { return nil }
        self.resetsAt = resetsAt
    }

    init(resetsAt: Date?) {
        self.resetsAt = resetsAt
    }

    /// The limit that lasts longer of this one and `other`: a limit with a time over one without.
    func later(than other: UsageLimit?) -> UsageLimit {
        guard let other, let theirs = other.resetsAt else { return self }
        guard let ours = resetsAt else { return other }
        return ours >= theirs ? self : other
    }

    /// The limit that lasts longest of `limits`; `nil` for none.
    static func latest(_ limits: [UsageLimit]) -> UsageLimit? {
        limits.reduce(nil) { $1.later(than: $0) }
    }

    /// The status of an agent at this limit.
    var status: AgentStatus { .limit(resetsAt: resetsAt) }
}
