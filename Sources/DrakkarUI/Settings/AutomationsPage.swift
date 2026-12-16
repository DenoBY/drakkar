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

/// What Settings › Automations shows, worked out from what the stores hold; no state of its own.
package enum AutomationsPage {
    /// The name of the prompt in the folder.
    package static let promptFile = Automation.promptFileName
    static let skillsPrefix = AutomationFolderEdits.skillsPrefix

    /// Whether the file at `path` in the automation's folder must stay: the prompt, or a skill's own file.
    static func isFixedFile(_ path: String) -> Bool {
        path == promptFile || path.hasSuffix("/\(AutomationSkillFile.fileName)")
    }
    package static let dataPrefix = "data/"
    private static let scriptSuffixes = [".sh", ".py"]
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

    // MARK: - Files

    /// True for a file that runs as a command.
    static func isScript(_ row: AutomationFileRow) -> Bool {
        row.isExecutable || scriptSuffixes.contains { row.path.lowercased().hasSuffix($0) }
    }

    /// The names of the automation's skills, in natural order.
    static func skills(in rows: [AutomationFileRow]) -> [String] {
        let names = rows.compactMap { row -> String? in
            guard row.path.hasPrefix(skillsPrefix) else { return nil }
            let parts = row.path.dropFirst(skillsPrefix.count).split(separator: "/")
            return parts.count > 1 ? String(parts[0]) : nil
        }
        return Array(Set(names)).sorted(by: natural)
    }

    /// The files of a skill by their path in it, `SKILL.md` first.
    static func skillFiles(_ name: String, in rows: [AutomationFileRow]) -> [AutomationFileRow] {
        let prefix = "\(skillsPrefix)\(name)/"
        return rows.filter { $0.path.hasPrefix(prefix) }
            .map { AutomationFileRow(path: String($0.path.dropFirst(prefix.count)), isExecutable: $0.isExecutable) }
            .sorted { left, right in
                if left.path == AutomationSkillFile.fileName { return true }
                if right.path == AutomationSkillFile.fileName { return false }
                return natural(left.path, right.path)
            }
    }

    /// The skill a path in the folder lies in and its path in the skill; `nil` for a path outside the skills.
    static func skillFile(at path: String) -> (skill: String, path: String)? {
        guard path.hasPrefix(skillsPrefix) else { return nil }
        let parts = path.dropFirst(skillsPrefix.count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// The files a link in an automation's own file may open, by their path in the folder: its own and those of its
    /// skills.
    static func linkableFiles(in rows: [AutomationFileRow]) -> [String] {
        ownRows(in: rows).map(\.path) + rows.map(\.path).filter { skillFile(at: $0) != nil }
    }

    /// The rows of an automation's own files in the tree, without what lies in a skill.
    static func ownRows(in rows: [AutomationFileRow]) -> [AutomationFileRow] {
        rows.filter { !$0.path.hasPrefix(skillsPrefix) }
    }

    /// The own files of an automation as folders and files, the prompt first.
    static func ownTree(in rows: [AutomationFileRow]) -> [FolderTreeNode] {
        FolderTreeNode.tree(of: ownRows(in: rows).map(\.path), main: promptFile)
    }

    /// The files of a skill as folders and files by their path in it, `SKILL.md` first.
    static func skillTree(_ name: String, in rows: [AutomationFileRow]) -> [FolderTreeNode] {
        FolderTreeNode.tree(of: skillFiles(name, in: rows).map(\.path), main: AutomationSkillFile.fileName)
    }

    /// The path in the automation's folder of a path in `skill`, or of the automation's own for `nil`.
    static func pathInFolder(_ path: String, skill: String?) -> String {
        skill.map { "\(skillsPrefix)\($0)/\(path)" } ?? path
    }

    /// Where the name of a new file goes among the rows of a tree: first in its folder, after the main file at the
    /// root.
    ///
    /// - Parameters:
    ///   - folder: The folder by its path in the tree; empty for the root.
    ///   - rows: The rows that show.
    /// - Returns: The index of the row it goes before; the end for none.
    static func placeOfNewName(in folder: String, among rows: [FolderTreeRow]) -> Int {
        if folder.isEmpty {
            let hasMain = rows.first.map { [promptFile, AutomationSkillFile.fileName].contains($0.node.path) } == true
            return hasMain ? 1 : 0
        }
        return rows.firstIndex { $0.node.path == folder }.map { $0 + 1 } ?? 0
    }

    /// The words at the right of the row of a script `Run first` or `Run after` picks, by its path in the folder.
    static func runNote(of path: String, automation: Automation?) -> String? {
        if path == automation?.runFirst { return "run first" }
        if path == automation?.runAfter { return "run after" }
        return nil
    }

    /// What `Run first` and `Run after` may pick: `data/` is not checked by Allow, so nothing runs from it.
    static func runnableScripts(in rows: [AutomationFileRow]) -> [String] {
        rows.filter { isScript($0) && !$0.isData }.map(\.path)
    }

    /// Why a path typed can't be a file here, `nil` when it can.
    ///
    /// - Parameters:
    ///   - path: The path from the root of the skill or the automation, the folder it was typed from included.
    ///   - renaming: The file renamed, `nil` for a new one.
    ///   - taken: The paths the place already has.
    ///   - skill: Whether it is a file of a skill rather than of the automation.
    /// - Returns: The reason, in words for the line under the name.
    static func fileNameProblem(_ path: String, renaming: String?, taken: [String], skill: Bool) -> String? {
        let owner = skill ? "skill" : "automation"
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let isOdd =
            path.hasPrefix("/") || path.hasSuffix("/") || path.contains("\\")
            || parts.contains { [".", "..", ""].contains($0) }
        let isReserved = !skill && (path == Automation.fileName || path.hasPrefix(skillsPrefix))
        if isOdd || isReserved { return "“\(path)” cannot be a file of the \(owner)" }
        let isTaken = taken.contains { $0 != renaming && $0.caseInsensitiveCompare(path) == .orderedSame }
        return isTaken ? "the \(owner) already has \(path)" : nil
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

    private static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    /// When a run went, as the Runs list shows it: `Today 08:04`, `Mon 08:03`, `Oct 26 09:00`.
    static func runDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(format(date, "HH:mm", calendar: calendar))" }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        )
        if let day = days.day, (0..<7).contains(day) { return format(date, "EEE HH:mm", calendar: calendar) }
        return format(date, "MMM d HH:mm", calendar: calendar)
    }

    /// When the next run goes: `Today 14:10`, `Tomorrow 08:00`, `Monday 09:00`, `Oct 26 09:00`.
    static func nextDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(format(date, "HH:mm", calendar: calendar))" }
        if calendar.isDateInTomorrow(date, relativeTo: now) {
            return "Tomorrow \(format(date, "HH:mm", calendar: calendar))"
        }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: date)
        )
        if let day = days.day, (0..<7).contains(day) { return format(date, "EEEE HH:mm", calendar: calendar) }
        return format(date, "MMM d HH:mm", calendar: calendar)
    }

    /// How long a run may go: a firing within it may have to wait for the run's end.
    static let runLimit: TimeInterval = 3600

    /// The next firing of an automation in words, `nil` when it has none.
    static func nextRun(of automation: Automation, now: Date, calendar: Calendar = .current) -> String? {
        automation.schedule.nextFiring(after: now, calendar: calendar, timeZone: calendar.timeZone)
            .map { nextDate($0, now: now, calendar: calendar) }
    }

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
            let started = "started \(tasks.count) task\(tasks.count == 1 ? "" : "s")"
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

    /// The rows of the Built-in group after Commands, by their names in `tools`.
    static let builtInTools = [
        AutomationToolName.webSearchName, AutomationToolName.webFetchName, AutomationToolName.subagentsName,
    ]
    /// The rows of the Built-in group: Commands and ``builtInTools``.
    static let builtInRowCount = builtInTools.count + 1

    /// Whether `name` is one of the agent's own tools, which the Built-in group shows.
    static func isBuiltIn(_ name: String) -> Bool {
        switch AutomationToolName(name) {
        case .server?, .secret?, nil: false
        case .anyCommand?, .command?, .webSearch?, .webFetch?, .subagents?: true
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
    static func builtInCount(in tools: [String]) -> Int {
        (commands(in: tools) == .off ? 0 : 1) + builtInTools.count(where: tools.contains)
    }

    /// `tools` after a click on the Built-in box: all on turns all off, otherwise the rest turns on.
    ///
    /// Commands off turns on any command; a list of commands stays as it is.
    static func togglingBuiltIn(in tools: [String]) -> [String] {
        guard builtInCount(in: tools) < builtInRowCount else { return tools.filter { !isBuiltIn($0) } }
        var result = commands(in: tools) == .off ? tools + [AutomationToolName.anyCommandName] : tools
        result += builtInTools.filter { !result.contains($0) }
        return result
    }

    /// The count beside Tools: the rows `tools` turn on, a list of commands being the one row Commands.
    static func toolRowsOn(in tools: [String]) -> Int {
        tools.count { !isCommand($0) } + (commands(in: tools) == .off ? 0 : 1)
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
        if item.kind == .project { return PathKey.tilde(PathKey.plain(value), home: home) }
        guard item.kind == .command, value.hasPrefix("!`"), value.hasSuffix("`"), value.count > 3 else { return value }
        return String(value.dropFirst(2).dropLast())
    }

    /// The first words of the yellow block.
    ///
    /// - Parameters:
    ///   - request: What waits.
    ///   - author: The agent that saved it through Drakkar's tools; `nil` when anything else changed it.
    /// - Returns: The words.
    static func allowHead(_ request: AutomationAllowRequest, author: AgentChangeAuthor? = nil) -> String {
        let then = "It runs only after you allow it:"
        if author != nil {
            return "An agent \(request.isNewAutomation ? "created" : "changed") this automation. \(then)"
        }
        return request.isNewAutomation
            ? "This automation is new on this Mac. \(then)"
            : "This automation changed. \(then)"
    }

    /// The muted line of a yellow block naming the agent that changed it: `Claude Code in billing · Today 11:02`.
    static func authorLine(_ author: AgentChangeAuthor, now: Date, calendar: Calendar = .current) -> String {
        "\(author.agent.productName) in \(author.place) · \(runDate(author.savedAt, now: now, calendar: calendar))"
    }

    /// The lines of the yellow block: what differs from the version last allowed, in its groups, as what was allowed
    /// needs no second look; all that runs, as Added for a new automation and without groups when no difference can
    /// be named, so the block is not left empty.
    ///
    /// A file that has a line of what runs is shown by that line alone; the commands are one line, Commands. The
    /// project's folder is shown under `home`, the home folder of the machine the automation runs on.
    static func allowRows(_ request: AutomationAllowRequest, home: URL?) -> [AllowRow] {
        let items = request.runs.map(\.item)
        if request.isNewAutomation { return runRows(items, commands: commands(of: items), in: .added, home: home) }
        let changed = Set(request.changes.map(\.path))
        let kept = request.runs.filter { !$0.isNew && namesFile($0.item) && changed.contains($0.item.value) }
        let added = request.runs.filter(\.isNew).map(\.item)
        let named = Set((kept.map(\.item) + added + request.removedRuns).filter(namesFile).map(\.value))
        let files = request.changes.filter { !named.contains($0.path) }
        let now = commands(of: items)
        let before = commands(of: items.filter { item in !added.contains(item) } + request.removedRuns)
        let commandsChanged = !same(now, before)
        let rows =
            runRows(added, commands: commandsChanged && now != .off ? now : nil, in: .added, home: home)
            + files.filter { $0.kind == .added }.map { AllowRow($0.path, in: .added) }
            + runRows(
                request.removedRuns,
                commands: commandsChanged && now == .off ? before : nil,
                in: .removed,
                home: home
            )
            + files.filter { $0.kind == .removed }.map { AllowRow($0.path, in: .removed) }
            + runRows(kept.map(\.item), commands: nil, in: .changed, home: home)
            + files.filter { $0.kind == .changed }.map { AllowRow($0.path, in: .changed) }
        return rows.isEmpty ? runRows(items, commands: now, in: nil, home: home) : rows
    }

    /// The rows of `items` in `group`, every command left out but for one row of `commands`, which goes where the
    /// first command stood, or first.
    private static func runRows(
        _ items: [AutomationRunItem],
        commands: AutomationCommands?,
        in group: AllowRow.Group?,
        home: URL?
    ) -> [AllowRow] {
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
        case .webSearch?: "Web search"
        case .webFetch?: "Web fetch"
        case .subagents?: "Subagents"
        case .anyCommand?, .command?, .server?, .secret?, nil: nil
        }
    }

    private static func namesFile(_ item: AutomationRunItem) -> Bool {
        switch item.kind {
        case .runFirst, .runAfter, .script: true
        case .project, .tool, .secretFrom, .command: false
        }
    }

    // MARK: - Names

    /// True when `left` goes before `right`, numbers by their value and without case, as a person sorts names.
    static func natural(_ left: String, _ right: String) -> Bool {
        left.localizedStandardCompare(right) == .orderedAscending
    }

    /// A skill's folder name from what was typed; empty when nothing of it can name a folder.
    static func skillSlug(_ name: String) -> String {
        FlowSlug.make(from: name, taken: [], fallback: "", reserved: [])
    }
}

extension Calendar {
    /// Whether `date` is the day after the day of `now`.
    fileprivate func isDateInTomorrow(_ date: Date, relativeTo now: Date) -> Bool {
        guard let next = self.date(byAdding: .day, value: 1, to: now) else { return false }
        return isDate(date, inSameDayAs: next)
    }
}
