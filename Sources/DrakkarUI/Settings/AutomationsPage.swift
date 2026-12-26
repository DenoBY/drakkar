import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation

/// A status word with its colour, as a row and the panel show what happens to an automation.
enum AutomationTone: Equatable {
    case plain
    case working
    case waiting
    case error

    /// The colour of the words; `nil` for the row's own.
    var color: RGBA? {
        switch self {
        case .plain: nil
        case .working: Theme.Color.statusWorking
        case .waiting: Theme.Color.statusWaiting
        case .error: Theme.Color.statusError
        }
    }
}

/// What happens to an automation, for its row and the panel's status line.
struct AutomationRowState: Equatable {
    var dot: DotStyle
    /// The second line of the row; a running one adds how long.
    var line: String
    /// The word beside the dot in the panel.
    var word: String
    var tone: AutomationTone = .plain
    /// When the run under way started.
    var runningSince: Date?
}

/// A group of the tree: a project or no project.
struct AutomationGroup: Equatable {
    var title: String
    var entries: [AutomationEntry]
}

/// One group of the Tools tab: the tools of a connection.
struct AutomationToolGroup: Equatable {
    struct Tool: Equatable {
        var name: String
        var about: String
    }

    var name: String
    var tools: [Tool]
    var failed = false
    /// Who the connection is bound to when the automation's project is not among them, empty for no one: only its
    /// tools still on show, to be turned off.
    var onlyFor: String?
    /// True for a connection not in Connections, deleted or renamed outside Drakkar: only its tools still on show.
    var isMissing = false

    /// What its row says when the automation can't take it: `missing`, `Shop only`, or `not bound` for one bound to
    /// no one.
    var blockedWords: String? {
        if isMissing { return "missing" }
        return onlyFor.map { $0.isEmpty ? "not bound" : "\($0) only" }
    }
    /// The variable of a plain secret, which is one switch: `env` on its row and no tools under it; `nil` for a server.
    var variable: String?
}

/// What the Commands row of the Tools tab turns on.
enum AutomationCommands: Equatable {
    case off
    /// Any command on this Mac, `bash`.
    case any
    /// Only these commands, such as `git log`, in the order the automation names them.
    case only([String])
}

extension AutomationsPage {
    /// The schedule a new `Custom` starts from.
    static let defaultCron = "0 8 * * 1-5"
    /// The time a schedule with a time starts from.
    static let defaultTime = AutomationTime(hour: 8, minute: 0)

    /// The choices of Tasks at once, the default one marked.
    static var tasksAtOnceOptions: [SettingsOption] {
        Automation.tasksAtOnceRange.map { count in
            SettingsOption(
                id: "\(count)",
                label: "\(count)",
                note: count == Automation.defaultTasksAtOnce ? "default" : nil
            )
        }
    }

    // MARK: - The tree

    /// The groups of the tree: projects by name, then those with none.
    static func groups(of entries: [AutomationEntry], projectName: (String) -> String) -> [AutomationGroup] {
        let byProject = Dictionary(grouping: entries) { $0.automation?.projectPath }
        let projects = byProject.keys.compactMap(\.self)
            .map { (path: $0, title: projectName($0)) }
            .sorted { natural($0.title, $1.title) }
        var groups = projects.map { AutomationGroup(title: $0.title, entries: byProject[$0.path] ?? []) }
        if let without = byProject[nil] { groups.append(AutomationGroup(title: "No project", entries: without)) }
        return groups
    }

    /// The folder of a project as an automation names it, with no `/` at its end.
    static func projectPath(of root: URL) -> String {
        PathKey.plain(root)
    }

    /// The name a project goes by when it is not among the known ones.
    static func fallbackProjectName(_ path: String) -> String {
        URL(filePath: path).lastPathComponent
    }

    /// The id of No project among the rows of an automation's Project.
    static let noProjectID = ""

    /// The rows of an automation's Project, the chosen one ticked.
    ///
    /// Every project Drakkar knows, those of groups too, and the chosen one if it no longer knows it, A–Z; then No
    /// project.
    ///
    /// - Parameters:
    ///   - known: The projects Drakkar knows, as the Welcome list has them.
    ///   - chosen: The folder of the automation's project, `nil` for none.
    ///   - note: Words on the right of a project's row, such as `3 repositories`.
    /// - Returns: The rows of the projects, and No project's.
    static func projectChoices(
        known: [Project],
        chosen: String?,
        note: (Project) -> String?
    ) -> (projects: [ProjectChoice], pinned: ProjectChoice) {
        var projects: [ProjectChoice] = []
        for project in known {
            let path = projectPath(of: project.root)
            guard !projects.contains(where: { $0.id == path }) else { continue }
            projects.append(ProjectChoice(id: path, name: project.name, isTicked: path == chosen, note: note(project)))
        }
        if let chosen, !projects.contains(where: { $0.id == chosen }) {
            projects.append(ProjectChoice(id: chosen, name: fallbackProjectName(chosen), isTicked: true))
        }
        projects.sort { natural($0.name, $1.name) }
        return (projects, ProjectChoice(id: noProjectID, name: "No project", isTicked: chosen == nil))
    }

    /// What happens to an automation.
    static func rowState(
        of entry: AutomationEntry,
        mode: AutomationRunMode,
        running: AutomationRun?,
        lastRun: AutomationRun?,
        stopReason: String? = nil,
        missingConnections: [String] = []
    ) -> AutomationRowState {
        if let reason = entry.brokenReason {
            return AutomationRowState(dot: .error, line: "failed: \(reason)", word: "failed: \(reason)", tone: .error)
        }
        if entry.allowRequest != nil {
            return AutomationRowState(dot: .waiting, line: "waits for Allow", word: "waits for Allow", tone: .waiting)
        }
        if let running {
            return AutomationRowState(
                dot: .working,
                line: "running",
                word: "running",
                tone: .working,
                runningSince: running.startedAt
            )
        }
        if entry.asked != nil {
            let words = "change waits for Allow"
            return AutomationRowState(dot: .waiting, line: words, word: words, tone: .waiting)
        }
        // Without the cause: the dot on Tools and the connection's group there name it.
        if !missingConnections.isEmpty {
            return AutomationRowState(dot: .error, line: "failed", word: "failed", tone: .error)
        }
        if let stopReason {
            return AutomationRowState(
                dot: .error,
                line: "failed: \(stopReason)",
                word: "failed: \(stopReason)",
                tone: .error
            )
        }
        if let lastRun, lastRun.status == .failed {
            let reason = "failed: \(lastRun.reason ?? "no result")"
            return AutomationRowState(dot: .error, line: reason, word: reason, tone: .error)
        }
        let schedule = entry.automation.map { scheduleText($0.schedule) } ?? ""
        if mode == .off { return AutomationRowState(dot: .idle, line: "off · \(schedule)", word: "off") }
        return entry.isEnabled
            ? AutomationRowState(dot: .done, line: schedule, word: "scheduled")
            : AutomationRowState(dot: .idle, line: schedule, word: "not scheduled")
    }

    /// Whether the status names the next run: not without a tick, while it waits, with `Off`, or while a connection it
    /// uses is missing, as that run would not go.
    static func showsNext(of entry: AutomationEntry, mode: AutomationRunMode, missingConnections: [String]) -> Bool {
        entry.isEnabled && entry.isRunnable && mode != .off && missingConnections.isEmpty
    }

    /// The tooltip of Tools while the automation uses connections not in Connections: `TOKEN is missing`.
    static func missingWords(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return "\(ConnectionsStore.sentence(names)) \(names.count == 1 ? "is" : "are") missing"
    }

    /// The schedule in words, as a row shows it.
    static func scheduleText(_ schedule: AutomationSchedule) -> String {
        switch schedule {
        case .manual: "Manual only"
        case .everyTenMinutes: "Every 10 minutes"
        case .everyHour: "Every hour"
        case .daily(let time): "Every day at \(time.text)"
        case .weekdays(let time): "Weekdays at \(time.text)"
        case .mondays(let time): "Mondays at \(time.text)"
        case .custom(let cron): cron.text
        }
    }

    /// The words of a cron expression that read as a time of day; other expressions have none.
    static func cronWords(_ cron: AutomationCron) -> String? {
        let fields = cron.text.split(separator: " ")
        guard fields.count == 5, fields[2] == "*", fields[3] == "*",
            let minute = Int(fields[0]),
            let hour = Int(fields[1]),
            let time = AutomationTime(hour: hour, minute: minute)
        else { return nil }
        switch fields[4] {
        case "*": return "At \(time.text), every day"
        case "1-5": return "At \(time.text), Monday to Friday"
        default: return nil
        }
    }

    // MARK: - Dates and numbers

    /// How long a run may go: a firing within it may have to wait for the run's end.
    static let runLimit: TimeInterval = 3600

    /// What follows the next run of an automation on a server: ` this Mac's time (Europe/Minsk); dev-1 runs it at
    /// 05:00 UTC`, the server's clock only when its zone is known.
    ///
    /// - Parameters:
    ///   - automation: The automation; its schedule reads this Mac's clock, the server fires by it.
    ///   - now: The moment of the reading.
    ///   - machine: The server's name.
    ///   - zone: The name of the server's own zone, `nil` when it did not tell.
    ///   - calendar: This Mac's calendar and zone.
    /// - Returns: The words, each with its leading space.
    static func serverClock(
        of automation: Automation,
        now: Date,
        machine: String,
        zone: String?,
        calendar: Calendar = .current
    ) -> String {
        let mine = " this Mac's time (\(calendar.timeZone.identifier))"
        guard let zone, let theirs = TimeZone(identifier: zone),
            let next = automation.schedule.nextFiring(after: now, calendar: calendar, timeZone: calendar.timeZone)
        else { return mine }
        var there = calendar
        there.timeZone = theirs
        return mine + "; \(machine) runs it at \(format(next, "HH:mm", calendar: there)) \(zoneName(zone))"
    }

    /// A zone as the When note names a server's: `UTC` for the names of UTC, the name otherwise.
    static func zoneName(_ identifier: String) -> String {
        let utc = [
            "UTC", "Etc/UTC", "Etc/UCT", "UCT", "GMT", "Etc/GMT", "Etc/Universal", "Universal", "Etc/Zulu", "Zulu",
        ]
        return utc.contains(identifier) ? "UTC" : identifier
    }

    /// A length of time: `1s`, `3m 12s`, `1h 00m`.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 { return String(format: "%dh %02dm", total / 3600, total % 3600 / 60) }
        if total >= 60 { return "\(total / 60)m \(total % 60)s" }
        return "\(total)s"
    }

    /// Tokens: `0`, `940`, `18.4k`.
    static func tokens(_ count: Int) -> String {
        count < 1000 ? "\(count)" : String(format: "%.1fk", Double(count) / 1000)
    }

    // MARK: - Runs

    /// How the Runs list names a run's status, and its dot.
    static func statusWords(_ status: AutomationRun.Status) -> (word: String, dot: DotStyle) {
        switch status {
        case .running: ("running", .working)
        case .done: ("done", .done)
        case .nothingToDo: ("nothing to do", .idle)
        case .failed: ("failed", .error)
        case .stopped: ("stopped", .idle)
        case .skipped: ("skipped", .idle)
        case .waitsForAllow: ("waits for Allow", .waiting)
        }
    }

    /// The Result column: what the run started, else what it recorded.
    static func resultWords(of run: AutomationRun, tasks: [InboxStartedTask]) -> String {
        if !tasks.isEmpty {
            let queued = tasks.count { $0.status == .queued }
            let started = "started " + plural(tasks.count, "task")
            return queued == 0 ? started : "\(started), \(queued) in queue"
        }
        if let summary = run.summary, !summary.isEmpty { return summary }
        if let reason = run.reason, !reason.isEmpty { return reason }
        return run.status == .running ? "agent working" : ""
    }

    /// What an open run without a result says instead.
    static func noResultWords(of run: AutomationRun) -> String {
        switch run.status {
        case .nothingToDo: run.summary ?? "The agent found nothing new."
        case .skipped: "Missed and past its window, so it did not run."
        case .stopped: "Stopped by you."
        case .failed: "Stopped: \(run.reason ?? "no result")."
        case .waitsForAllow: run.reason ?? "It waits for Allow."
        case .running, .done: "No result text."
        }
    }

    /// How a started task's status reads in an open run.
    static func taskWords(_ status: InboxStartedTask.Status) -> (word: String, dot: DotStyle) {
        switch status {
        case .working: ("working", .working)
        case .done: ("done", .done)
        case .needsYou: ("needs you", .waiting)
        case .queued: ("in queue", .idle)
        }
    }

    // MARK: - Tools

    /// The hint under Run after: the result as a file, and `$NAME` of each plain secret turned on in Tools.
    static func runAfterHint(secrets: [String]) -> String {
        let start = "A script that runs after the agent and spends no tokens. It gets the result as a file"
        guard !secrets.isEmpty else { return start + "." }
        let variables = secrets.map { "$" + ConnectionEnv.variable(of: $0) }.joined(separator: ", ")
        return start + ", and the secrets turned on in Tools: \(variables)."
    }

    /// The rows of the Built-in group after Commands that `agent` has, by their names in `tools`.
    static func builtInTools(for agent: AgentKind) -> [String] {
        (agent.definition?.automationTools ?? []).filter { $0 != .anyCommand }.map(\.name)
    }

    /// The rows of the Built-in group of `agent`: Commands and ``builtInTools(for:)``.
    static func builtInRowCount(for agent: AgentKind) -> Int { builtInTools(for: agent).count + 1 }

    /// Why a tool that is on does nothing for `agent`: it was turned on for another one.
    static func whyNotUsed(_ tool: String, by agent: AgentKind) -> String {
        if tool == AutomationToolName.networkName {
            return "\(agent.displayName)’s commands reach the network without it"
        }
        let other = AgentKind.offered(for: .automations).first { builtInTools(for: $0).contains(tool) }
        return "Not in \(agent.displayName)" + (other.map { " · was on for \($0.displayName)" } ?? "")
    }

    /// Whether `name` is one of the agent's own tools, which the Built-in group shows.
    static func isBuiltIn(_ name: String) -> Bool {
        switch AutomationToolName(name) {
        case .server?, .secret?, nil: false
        case .anyCommand?, .command?, .network?, .webSearch?, .webFetch?, .subagents?: true
        }
    }

    private static func isCommand(_ name: String) -> Bool {
        switch AutomationToolName(name) {
        case .anyCommand?, .command?: true
        default: false
        }
    }

    /// What of the commands `tools` turn on.
    static func commands(in tools: [String]) -> AutomationCommands {
        let names = tools.compactMap(AutomationToolName.init)
        if names.contains(.anyCommand) { return .any }
        let commands = names.compactMap { name -> String? in
            if case .command(let command) = name { command } else { nil }
        }
        return commands.isEmpty ? .off : .only(commands)
    }

    /// `tools` after a click on the Commands box: off turns on any command, anything else turns off.
    ///
    /// A click never widens a list of commands to any command.
    static func togglingCommands(in tools: [String]) -> [String] {
        guard commands(in: tools) == .off else { return tools.filter { !isCommand($0) } }
        return tools + [AutomationToolName.anyCommandName]
    }

    /// `tools` without `command` in the list; with the last one gone, Commands is off.
    static func removing(command: String, from tools: [String]) -> [String] {
        let name = AutomationToolName.command(command).name
        return tools.filter { $0 != name }
    }

    /// How many rows of the Built-in group `tools` turn on.
    static func builtInCount(in tools: [String], for agent: AgentKind) -> Int {
        (commands(in: tools) == .off ? 0 : 1) + builtInTools(for: agent).count(where: tools.contains)
    }

    /// `tools` after a click on the Built-in box: all on turns all off, otherwise the rest turns on.
    ///
    /// Commands off turns on any command; a list of commands stays as it is.
    static func togglingBuiltIn(in tools: [String], for agent: AgentKind) -> [String] {
        let rows = builtInTools(for: agent)
        guard builtInCount(in: tools, for: agent) < builtInRowCount(for: agent) else {
            return tools.filter { !isCommand($0) && !rows.contains($0) }
        }
        var result = commands(in: tools) == .off ? tools + [AutomationToolName.anyCommandName] : tools
        result += rows.filter { !result.contains($0) }
        return result
    }

    /// The count beside Tools: the rows `tools` turn on, a list of commands being the one row Commands.
    static func toolRowsOn(in tools: [String], for agent: AgentKind) -> Int {
        let rows = builtInTools(for: agent)
        return tools.count { !isCommand($0) && (!isBuiltIn($0) || rows.contains($0)) }
            + (commands(in: tools) == .off ? 0 : 1)
    }

    /// The groups of the Tools tab: each connection with what it offers, and what stays on without a connection
    /// to show it, so that nothing the agent gets is out of sight.
    ///
    /// - Parameters:
    ///   - connections: The connections, each group named by its full name.
    ///   - statuses: How talking to their servers went.
    ///   - turnedOn: The tools turned on, except Drakkar's own; the agent's own, which Built-in shows, are left
    ///     out.
    ///   - folders: The folders of the connections, which the name of a tool turned on may start with.
    ///   - boundElsewhere: Who the connections not bound to the automation's project are bound to, by connection, as
    ///     `Shop` or `Shop, Primrose`, empty for no one.
    ///   - missing: The connections the automation uses that are not in Connections; their groups come first.
    /// - Returns: The groups, those with no tools left out.
    static func toolGroups(
        connections: [Connection],
        statuses: [String: MCPServerStatus],
        turnedOn: [String],
        folders: Set<String> = [],
        boundElsewhere: [String: String] = [:],
        missing: [String] = []
    ) -> [AutomationToolGroup] {
        var left = turnedOn.filter { !isBuiltIn($0) }
        var groups: [AutomationToolGroup] = []
        for connection in connections {
            let prefix = "\(connection.name)."
            if connection.kind == .secret {
                // A plain secret is one switch: in the environment or not.
                let name = AutomationToolName.secret(connection.name).name
                let isOn = left.contains(name)
                left.removeAll { $0 == name }
                let only = boundElsewhere[connection.name]
                guard only == nil || isOn else { continue }
                groups.append(
                    AutomationToolGroup(
                        name: connection.name,
                        tools: [AutomationToolGroup.Tool(name: name, about: "")],
                        onlyFor: only,
                        variable: ConnectionEnv.variable(of: connection.name)
                    )
                )
                continue
            }
            if let project = boundElsewhere[connection.name] {
                let about = Dictionary(
                    offered(by: connection, status: statuses[connection.name]).map { ($0.name, $0.about) }
                ) { first, _ in first }
                let on = left.filter { $0.hasPrefix(prefix) }.map {
                    AutomationToolGroup.Tool(name: $0, about: about[$0] ?? "")
                }
                left.removeAll { $0.hasPrefix(prefix) }
                if !on.isEmpty {
                    groups.append(AutomationToolGroup(name: connection.name, tools: on, onlyFor: project))
                }
                continue
            }
            var tools = offered(by: connection, status: statuses[connection.name])
            let shown = Set(tools.map(\.name))
            tools += left.filter { $0.hasPrefix(prefix) && !shown.contains($0) }
                .map { AutomationToolGroup.Tool(name: $0, about: "") }
            left.removeAll { $0.hasPrefix(prefix) }
            guard !tools.isEmpty else { continue }
            var isFailed = false
            if case .failed = statuses[connection.name] { isFailed = true }
            groups.append(AutomationToolGroup(name: connection.name, tools: tools, failed: isFailed))
        }
        groups.insert(contentsOf: missingGroups(missing, left: &left), at: 0)
        let others = Dictionary(grouping: left) { name in
            guard case .server(let server, _)? = AutomationToolName(name, folders: folders) else { return name }
            return server
        }
        for name in others.keys.sorted(by: natural) {
            let tools = (others[name] ?? []).map { AutomationToolGroup.Tool(name: $0, about: "") }
            groups.append(AutomationToolGroup(name: name, tools: tools))
        }
        return groups
    }

    /// The groups of `missing`, each by the connection's name with its tools in `left`, which loses them.
    private static func missingGroups(_ missing: [String], left: inout [String]) -> [AutomationToolGroup] {
        var groups: [AutomationToolGroup] = []
        for name in missing {
            let secret = AutomationToolName.secret(name).name
            let tools = left.filter { $0 == secret || $0.hasPrefix("\(name).") }
            guard !tools.isEmpty else { continue }
            left.removeAll(where: tools.contains)
            groups.append(
                AutomationToolGroup(
                    name: name,
                    tools: tools.map { AutomationToolGroup.Tool(name: $0, about: "") },
                    isMissing: true,
                    variable: tools == [secret] ? ConnectionEnv.variable(of: name) : nil
                )
            )
        }
        return groups
    }

    /// What Add connection opens with for the missing connection of `group`: its name, in its folder while that is
    /// there, and its kind as far as its tools tell.
    ///
    /// - Parameters:
    ///   - group: The group of a connection not in Connections.
    ///   - folders: The folders of the connections.
    /// - Returns: The form's first values.
    static func addDraft(forMissing group: AutomationToolGroup, folders: Set<String>) -> ConnectionAddDraft {
        var draft = ConnectionAddDraft(name: group.name)
        if let folder = ConnectionName.folder(of: group.name), folders.contains(folder) {
            draft.folder = folder
            draft.name = ConnectionName.short(of: group.name)
        }
        let sshTools = ["exec", SSHFileTool.downloadName, SSHFileTool.uploadName].map { "\(group.name).\($0)" }
        if group.variable != nil {
            draft.mode = .secret
        } else if group.tools.allSatisfy({ sshTools.contains($0.name) }) {
            // An MCP server's name comes from the JSON pasted in: only SSH has a field for it.
            draft.mode = .ssh
        }
        return draft
    }

    private static func offered(by connection: Connection, status: MCPServerStatus?) -> [AutomationToolGroup.Tool] {
        switch connection.kind {
        case .ssh(let server):
            return [
                AutomationToolGroup.Tool(name: "\(connection.name).exec", about: "Run a command on \(server.host)"),
                AutomationToolGroup.Tool(
                    name: "\(connection.name).\(SSHFileTool.downloadName)",
                    about: "Download a file from \(server.host)"
                ),
                AutomationToolGroup.Tool(
                    name: "\(connection.name).\(SSHFileTool.uploadName)",
                    about: "Upload a file to \(server.host)"
                ),
            ]
        case .secret:
            return []
        case .mcpStdio, .mcpHTTP:
            guard case .connected(let tools) = status else { return [] }
            return tools.map {
                AutomationToolGroup.Tool(name: "\(connection.name).\($0.name)", about: firstLine(of: $0.description))
            }
        }
    }

    private static func firstLine(of text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    // MARK: - Allow

    /// How a line of what runs starts in the yellow block.
    static func runLabel(_ kind: AutomationRunItem.Kind) -> String {
        switch kind {
        case .agent: "agent"
        case .project: "project"
        case .tool: "tool"
        case .runFirst: "run first"
        case .runAfter: "run after"
        case .secretFrom: "secret from"
        case .script: "script"
        case .command: "command"
        }
    }

    /// A line of what runs as the yellow block shows it: a command without what marks it in the file, the project's
    /// folder under `home`, the home folder of the machine the automation runs on.
    static func runValue(_ item: AutomationRunItem, home: URL?) -> String {
        let value = item.value
        if item.kind == .agent { return AgentKind(rawValue: value)?.displayName ?? value }
        if item.kind == .project { return PathKey.tilde(PathKey.plain(value), home: home) }
        guard item.kind == .command, value.hasPrefix("!`"), value.hasSuffix("`"), value.count > 3 else { return value }
        return String(value.dropFirst(2).dropLast())
    }

    static func allowHead(_ request: AutomationAllowRequest) -> String {
        let then = "It runs only after you allow it:"
        return request.isNewAutomation
            ? "This automation is new on this Mac. \(then)" : "This automation changed. \(then)"
    }

    static func requestRows(_ asked: AutomationAsked, over entry: AutomationEntry, home: URL?) -> [AllowRow] {
        if asked.isNew { return allowRows(asked.request, home: home) }
        let texts = Set(asked.texts.map(\.path))
        var request = asked.request
        request.changes.removeAll { Automation.isSettingsFile($0.path) || texts.contains($0.path) }
        return differences(in: request, home: home)
            + settingRows(from: entry.automation, to: asked.automation)
            + asked.texts.flatMap { text in
                [(text.added, AllowRow.Group.added), (text.removed, .removed)].compactMap { lines, group in
                    lines.isEmpty ? nil : AllowRow("\(text.path)\n\(lines.joined(separator: "\n"))", in: group)
                }
            }
    }

    private static func settingRows(from old: Automation?, to new: Automation) -> [AllowRow] {
        let shownByRuns: Set<String> = ["id", "agent", "tools", "project", "run_first", "run_after"]
        let was = old?.fields ?? [:]
        let now = new.fields
        return Set(was.keys).union(now.keys).subtracting(shownByRuns).sorted().compactMap { key in
            guard was[key] != now[key], let value = now[key] ?? was[key] else { return nil }
            let label = key.replacing("_", with: " ")
            let isAdded = now[key] != nil
            let words =
                if key == "when" { scheduleText(new.schedule) } else if let text = value.stringValue { text } else {
                    value.intValue.map(String.init) ?? ""
                }
            return AllowRow("\(label) \(words)", in: isAdded ? .added : .removed)
        }
    }

    /// The lines of the yellow block: what differs from the version last allowed, in its groups, as what was allowed
    /// needs no second look; all that runs, as Added for a new automation and without groups when no difference can
    /// be named, so the block is not left empty.
    ///
    /// A file that has a line of what runs is shown by that line alone; the commands are one line, Commands. The
    /// project's folder is shown under `home`, the home folder of the machine the automation runs on.
    static func allowRows(_ request: AutomationAllowRequest, home: URL?) -> [AllowRow] {
        let items = request.runs.map(\.item)
        let all = { (group: AllowRow.Group?) in
            [agentRow(agent(of: items), in: group)]
                + runRows(items, commands: commands(of: items), in: group, home: home)
        }
        if request.isNewAutomation { return all(.added) }
        let rows = differences(in: request, home: home)
        return rows.isEmpty ? all(nil) : rows
    }

    private static func agent(of items: [AutomationRunItem]) -> AutomationRunItem {
        items.first { $0.kind == .agent } ?? AutomationRunItem(kind: .agent, value: AgentKind.impliedAgent.rawValue)
    }

    private static func agentRow(_ agent: AutomationRunItem, in group: AllowRow.Group?) -> AllowRow {
        AllowRow(runText(agent, home: nil), in: group)
    }

    private static func differences(in request: AutomationAllowRequest, home: URL?) -> [AllowRow] {
        let items = request.runs.map(\.item)
        let changed = Set(request.changes.map(\.path))
        let kept = request.runs.filter { !$0.isNew && namesFile($0.item) && changed.contains($0.item.value) }
        let added = request.runs.filter(\.isNew).map(\.item)
        let named = Set((kept.map(\.item) + added + request.removedRuns).filter(namesFile).map(\.value))
        let files = request.changes.filter { !named.contains($0.path) }
        let now = commands(of: items)
        let before = commands(of: items.filter { item in !added.contains(item) } + request.removedRuns)
        let commandsChanged = !same(now, before)
        let agent = agent(of: items)
        let agentBefore = self.agent(of: items.filter { !added.contains($0) } + request.removedRuns)
        let agentChanged = agent != agentBefore
        return (agentChanged ? [agentRow(agent, in: .added)] : [])
            + runRows(added, commands: commandsChanged && now != .off ? now : nil, in: .added, home: home)
            + files.filter { $0.kind == .added }.map { AllowRow($0.path, in: .added) }
            + (agentChanged ? [agentRow(agentBefore, in: .removed)] : [])
            + runRows(
                request.removedRuns,
                commands: commandsChanged && now == .off ? before : nil,
                in: .removed,
                home: home
            )
            + files.filter { $0.kind == .removed }.map { AllowRow($0.path, in: .removed) }
            + runRows(kept.map(\.item), commands: nil, in: .changed, home: home)
            + files.filter { $0.kind == .changed }.map { AllowRow($0.path, in: .changed) }
    }

    /// The rows of `items` in `group`, every command left out but for one row of `commands`, which goes where the
    /// first command stood, or first.
    private static func runRows(
        _ items: [AutomationRunItem],
        commands: AutomationCommands?,
        in group: AllowRow.Group?,
        home: URL?
    ) -> [AllowRow] {
        let items = items.filter { $0.kind != .agent }
        var rows = items.filter { !isCommandRun($0) }.map { AllowRow(runText($0, home: home), in: group) }
        guard let commands, let text = commandsText(commands) else { return rows }
        let place = items.firstIndex(where: isCommandRun).map { at in items[..<at].count { !isCommandRun($0) } } ?? 0
        rows.insert(AllowRow(text, in: group), at: place)
        return rows
    }

    /// What of the commands the tools among `items` turn on.
    private static func commands(of items: [AutomationRunItem]) -> AutomationCommands {
        commands(in: items.filter { $0.kind == .tool }.map(\.value))
    }

    /// Whether `left` and `right` turn on the same commands, in whatever order they are named.
    private static func same(_ left: AutomationCommands, _ right: AutomationCommands) -> Bool {
        if case .only(let one) = left, case .only(let other) = right { return Set(one) == Set(other) }
        return left == right
    }

    /// `Commands: only git log, git show, writing only to data/`; `nil` for commands off.
    private static func commandsText(_ commands: AutomationCommands) -> String? {
        switch commands {
        case .off: nil
        case .any: "Commands: any command, writing only to data/"
        case .only(let list): "Commands: only \(list.joined(separator: ", ")), writing only to data/"
        }
    }

    private static func isCommandRun(_ item: AutomationRunItem) -> Bool {
        item.kind == .tool && isCommand(item.value)
    }

    private static func runText(_ item: AutomationRunItem, home: URL?) -> String {
        if item.kind == .tool, let title = builtInTitle(item.value) { return title }
        return "\(runLabel(item.kind)) \(runValue(item, home: home))"
    }

    /// The name the Built-in group and Allow give a tool of the agent's own other than a command: `Web search`.
    static func builtInTitle(_ name: String) -> String? {
        switch AutomationToolName(name) {
        case .network?: "Network"
        case .webSearch?: "Web search"
        case .webFetch?: "Web fetch"
        case .subagents?: "Subagents"
        case .anyCommand?, .command?, .server?, .secret?, nil: nil
        }
    }

    private static func namesFile(_ item: AutomationRunItem) -> Bool {
        switch item.kind {
        case .runFirst, .runAfter, .script: true
        case .agent, .project, .tool, .secretFrom, .command: false
        }
    }
}
