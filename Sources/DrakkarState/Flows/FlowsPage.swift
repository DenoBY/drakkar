import DrakkarCore
import DrakkarServices
import Foundation

/// A group of lines on Settings › Flows, in page order: the moment of claude's work the line acts at.
package enum FlowGroup: CaseIterable, Sendable, Hashable {
    case always, eachMessage, whenFits, handsWorkTo, aroundTools, beforeFinishing, otherHooks

    /// The group's name in a sentence, such as `When claude uses a tool`.
    package var name: String {
        switch self {
        case .always: "At session start"
        case .eachMessage: "When you send a message"
        case .whenFits: "When claude sees it fits"
        case .handsWorkTo: "Claude hands work to"
        case .aroundTools: "When claude uses a tool"
        case .beforeFinishing: "Before claude says done"
        case .otherHooks: "Other hooks"
        }
    }

    /// The caps heading over the group.
    package var title: String { name.uppercased() }
}

extension FlowLine {
    /// The group the page lists the line in; `nil` for an imported plugin, a block of SETS instead.
    package var group: FlowGroup? {
        switch kind {
        case .rule: .always
        case .messageCommand: .eachMessage
        case .ruleWhenFits, .skill: .whenFits
        case .role, .roleDone: .handsWorkTo
        case .toolCheck: .aroundTools
        case .finishCheck: .beforeFinishing
        case .rawHook: .otherHooks
        case .plugin: nil
        }
    }
}

/// A line as Settings › Flows lists it.
package struct FlowRow: Sendable, Hashable, Identifiable {
    package var line: FlowLine
    /// A "when it finishes" line shown under its role.
    package var isNested: Bool

    package var id: String { line.id }
}

/// A group of the page with its lines, on the page itself or inside a set.
package struct FlowSection: Sendable, Hashable, Identifiable {
    package var group: FlowGroup
    package var rows: [FlowRow]
    /// Unique on the page: `lines/<group>`, or `set/<set>/<group>` inside a set.
    package var id: String
}

/// A set of the flow on the page: its row, and its lines in groups when it is expanded.
package struct FlowSetBlock: Sendable, Hashable, Identifiable {
    package var set: FlowSet
    package var sections: [FlowSection]

    package var id: String { "set/" + set.id }

    /// The lines in the set, in page order.
    package var lines: [FlowLine] { sections.flatMap { $0.rows.map(\.line) } }
}

/// An imported plugin of the flow, a block of SETS after the sets.
package struct FlowPluginBlock: Sendable, Hashable, Identifiable {
    /// The flow's line that loads it.
    package var line: FlowLine

    package var id: String { "plugin/" + line.id }
}

/// What Settings › Flows lists of a flow, top to bottom: SETS (sets, then plugins), then the lines
/// in no set by group.
package struct FlowLayout: Sendable, Hashable {
    package var sets: [FlowSetBlock]
    package var plugins: [FlowPluginBlock]
    package var sections: [FlowSection]

    /// Whether the page shows SETS.
    package var hasSets: Bool { !sets.isEmpty || !plugins.isEmpty }
    /// Whether the page shows nothing at all.
    package var isEmpty: Bool { !hasSets && sections.isEmpty }
}

/// A kind of line the page's + Add menu creates, empty and open.
package enum FlowAddition: CaseIterable, Sendable, Hashable {
    case rule, ruleWhenFits, skill, messageCommand, role, finishCheck, toolCheck, rawHook

    /// The menu item's words.
    package var label: String {
        switch self {
        case .rule: "A rule"
        case .ruleWhenFits: "A rule for some tasks"
        case .skill: "A skill"
        case .messageCommand, .toolCheck: "A command"
        case .role: "A role"
        case .finishCheck: "A command or check"
        case .rawHook: "Another hook…"
        }
    }

    /// The group the new line goes to.
    package var group: FlowGroup {
        FlowsPage.blank(self, id: fallbackID).group ?? .always
    }

    /// True for the item the menu sets apart with a divider.
    package var startsSection: Bool { self == .rawHook }

    /// The line id when the user saves it before naming it.
    var fallbackID: String {
        switch self {
        case .rule, .ruleWhenFits: "rule"
        case .skill: "skill"
        case .messageCommand, .toolCheck: "command"
        case .role: "role"
        case .finishCheck: "check"
        case .rawHook: "hook"
        }
    }
}

/// Why a line waits for the user's Allow, as the page names it.
package enum FlowWaitReason: Sendable, Hashable {
    /// An agent's tool call wrote it.
    case added(AgentKind)
    /// The user added it from `~/.claude`, and it runs something the sheet did not show.
    case imported
    /// A skill or "when the task fits" rule whose text runs a command as it loads, with no change
    /// Drakkar saw.
    case runsCommand
    /// A skill whose only runnable part is an executable file next to SKILL.md, with no change
    /// Drakkar saw.
    case runsScript
    /// It was changed outside Drakkar.
    case outside
}

/// An earlier version of a line, as the History menu lists it.
package struct FlowHistoryEntry: Sendable, Hashable {
    /// The line as it was; `nil` when that text no longer reads.
    package var line: FlowLine?
    /// When it was replaced.
    package var date: Date?
    /// Who wrote it; `nil` for a version kept before Drakkar noted it.
    package var changedBy: FlowVersionAuthor?
}

/// An earlier version of a file of a skill folder, as the History menu lists it.
package struct FlowFileHistoryEntry: Sendable, Hashable {
    /// The file's text then.
    package var text: String
    /// When it was replaced.
    package var date: Date?
    /// Who wrote it; `nil` when Drakkar did not note it.
    package var changedBy: FlowVersionAuthor?
}

/// A project in the Projects… list of a flow.
package struct FlowProjectChoice: Sendable, Hashable, Identifiable {
    package var root: URL
    package var name: String
    /// True when the project is on this flow.
    package var isTicked: Bool
    /// Empty when ticked; otherwise what the project is on: `uses Default` or `own: Fast`.
    package var note: String
    /// False for a project ticked in the default flow's list: it leaves the default only by
    /// getting a flow of its own.
    package var canToggle: Bool

    package var id: String { PathKey.normalized(root) }
}

/// What Settings › Flows shows of a flow, worked out from the flow alone.
package enum FlowsPage {
    /// The id the page gives a new line until it is saved.
    package static let draftID = "+new"

    /// The flow as the page lists it.
    ///
    /// Each set holds the lines ``Flow/setOf(_:)`` puts in it, so a role's "when it finishes" lines
    /// go with the role; a line naming a set the flow does not have stays in its group, where it
    /// shows as off. Groups come in page order and empty ones are left out; each role's "when it
    /// finishes" lines follow the role, nested, and one whose role is elsewhere comes last, not nested.
    package static func layout(of flow: Flow) -> FlowLayout {
        let known = Set(flow.sets.map(\.id))
        func setID(_ line: FlowLine) -> String? {
            flow.setOf(line).flatMap { known.contains($0) ? $0 : nil }
        }
        let sets = flow.sets.map { set in
            FlowSetBlock(set: set, sections: sections(flow.lines.filter { setID($0) == set.id }, in: "set/\(set.id)"))
        }
        let plugins = flow.lines.filter { $0.group == nil }.map { FlowPluginBlock(line: $0) }
        let free = flow.lines.filter { setID($0) == nil && $0.group != nil }
        return FlowLayout(sets: sets, plugins: plugins, sections: sections(free, in: "lines"))
    }

    private static func sections(_ lines: [FlowLine], in scope: String) -> [FlowSection] {
        FlowGroup.allCases.compactMap { group in
            let lines = lines.filter { $0.group == group }
            guard !lines.isEmpty else { return nil }
            return FlowSection(
                group: group,
                rows: group == .handsWorkTo ? roleRows(lines) : lines.map(row),
                id: "\(scope)/\(group.name)"
            )
        }
    }

    /// What a set holds, in words: `1 skill · 1 check · 1 command`, or `empty`.
    package static func summary(of block: FlowSetBlock) -> String {
        summary(counting: block.lines.compactMap(noun(of:)))
    }

    /// `2 skills · 1 role · 1 hook` from the nouns of the things counted, in ``summaryNouns`` order.
    static func summary(counting nouns: [String]) -> String {
        let parts = summaryNouns.compactMap { noun -> String? in
            let count = nouns.count { $0 == noun }
            return count == 0 ? nil : count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
        }
        return parts.isEmpty ? "empty" : parts.joined(separator: " · ")
    }

    private static let summaryNouns = ["rule", "skill", "role", "check", "command", "hook"]

    private static func noun(of line: FlowLine) -> String? {
        switch line.kind {
        case .rule, .ruleWhenFits: "rule"
        case .skill: "skill"
        case .role: "role"
        case .roleDone, .toolCheck, .finishCheck: "check"
        case .messageCommand: "command"
        case .rawHook: "hook"
        case .plugin: nil
        }
    }

    private static func row(_ line: FlowLine) -> FlowRow {
        FlowRow(line: line, isNested: false)
    }

    private static func roleRows(_ lines: [FlowLine]) -> [FlowRow] {
        let roles = Set(
            lines.compactMap { line -> String? in
                if case .role = line.kind { return line.id }
                return nil
            }
        )
        func finishing(_ role: String) -> [FlowRow] {
            lines.filter { roleOfDone($0) == role }.map { FlowRow(line: $0, isNested: true) }
        }
        var rows: [FlowRow] = []
        for line in lines {
            if case .role = line.kind {
                rows.append(row(line))
                rows += finishing(line.id)
            }
        }
        rows += lines.filter { roleOfDone($0).map { !roles.contains($0) } ?? false }.map(row)
        return rows
    }

    private static func roleOfDone(_ line: FlowLine) -> String? {
        if case .roleDone(let done) = line.kind { return done.role }
        return nil
    }

    // MARK: - Rows

    /// The row's words: the line's title, a "when it finishes" line led by `↳`; empty for a new line.
    package static func title(of row: FlowRow) -> String {
        guard case .roleDone = row.line.kind else { return row.line.title }
        return "↳ " + (row.line.title.isEmpty ? "When it finishes" : row.line.title)
    }

    /// The line under a closed line's name: its own About, else for a skill the first sentence of its
    /// `when` and for a role the first sentence of its call-it-for; empty for any other line.
    package static func about(of line: FlowLine) -> String {
        let own = line.about.trimmingCharacters(in: .whitespaces)
        guard own.isEmpty else { return own }
        switch line.kind {
        case .skill(let skill): return firstSentence(skill.when)
        case .role(let role): return firstSentence(role.callItFor)
        default: return ""
        }
    }

    /// The line under the name of a line waiting for Allow: what Allow lets run, never an About —
    /// the agent that added the line wrote that, and Allow must not rest on its words.
    ///
    /// The whole command or hook, every line of it, with when it runs where the row's note would
    /// say it: the row's own Allow approves all of that.
    package static func waitingAbout(of line: FlowLine) -> String {
        if let runs = runsText(of: line) { return runs }
        guard let command = command(of: line) else { return "Runs: " + summary(of: line) }
        switch line.kind {
        case .toolCheck(let check): return "Runs \(toolMoment(check)): \(command)"
        case .finishCheck(let check): return "Runs \(finishMoment(check)): \(command)"
        case .rawHook(let hook): return "Runs at \(hookMoment(hook)): \(command)"
        default: return "Runs: " + command
        }
    }

    /// The command or hook of a line, whole, as its one field holds it; `nil` for a line without one.
    static func command(of line: FlowLine) -> String? {
        switch line.kind {
        case .roleDone(let done): done.command
        case .messageCommand(let command): command.command
        case .toolCheck(let check): if case .command(let text) = check.action { text } else { nil }
        case .finishCheck(let check): if case .command(let text) = check.action { text } else { nil }
        case .rawHook(let hook): hook.handler
        default: nil
        }
    }

    /// The one field of the open line that shows all a line runs: its command or hook, or the text
    /// of a skill or "when the task fits" rule; `nil` when part of it is elsewhere, as a skill's
    /// executable file.
    private static func runningField(of line: FlowLine) -> String? {
        switch line.kind {
        case .skill(let skill): skill.files.contains(where: \.executable) ? nil : skill.body
        case .ruleWhenFits(_, let text): text
        default: command(of: line)
        }
    }

    /// `text` up to its first `. `, line break or closing period.
    private static func firstSentence(_ text: String) -> String {
        var sentence = firstLine(text)
        if let stop = sentence.range(of: ". ") {
            sentence = String(sentence[..<stop.lowerBound])
        }
        if sentence.hasSuffix(".") {
            sentence.removeLast()
        }
        return sentence.trimmingCharacters(in: .whitespaces)
    }

    /// The short note on the right of a line, such as `Opus · reads only` or `after editing files`;
    /// never a command, which the user reads in the open line.
    package static func detail(of line: FlowLine, in flow: Flow) -> String {
        switch line.kind {
        case .rule, .skill, .messageCommand, .plugin:
            return ""
        case .ruleWhenFits(let when, _):
            return whenPhrase(when)
        case .role(let role):
            return modelName(role.model, inSentence: true) + " · " + (role.access == .readOnly ? "reads only" : "edits")
        case .roleDone(let done):
            return "if it fails, the \(roleTitle(done.role, in: flow)) fixes it"
        case .toolCheck(let check):
            return toolMoment(check)
        case .finishCheck(let check):
            return finishMoment(check)
        case .rawHook(let hook):
            return hookMoment(hook)
        }
    }

    private static func finishMoment(_ check: FlowFinishCheck) -> String {
        check.condition == .filesChanged ? "when files changed" : "every reply"
    }

    private static func hookMoment(_ hook: FlowRawHook) -> String {
        hook.matcher.isEmpty ? hook.event : "\(hook.event) · \(hook.matcher)"
    }

    /// When a tool check acts, in words: `before approving a plan`, `after editing files`, `when
    /// running a command fails`.
    package static func toolMoment(_ check: FlowToolCheck) -> String {
        let words = toolWords(check.tools)
        return switch check.timing {
        case .before: "before \(words)"
        case .after: "after \(words)"
        case .afterFailure: "when \(words) fails"
        }
    }

    /// The tools of a tool check in words, such as `editing files, running git commit*`; `any tool`
    /// for none.
    ///
    /// Read as the hooks read them: items are separated by commas, `Tool: pattern` and
    /// `Tool(pattern)` name a pattern, and plain names are also separated by `|`. A tool Drakkar has no
    /// words for keeps its name; the same words come once.
    package static func toolWords(_ tools: String) -> String {
        var words: [String] = []
        for item in tools.split(separator: ",") {
            let text = item.trimmingCharacters(in: .whitespaces)
            if let (tool, pattern) = FlowHooks.splitPattern(text) {
                words.append(tool == "Bash" ? "running \(pattern)" : "\(toolWord(tool) ?? tool) \(pattern)")
            } else {
                words += text.split(separator: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .map { toolWord($0) ?? $0 }
            }
        }
        var seen: Set<String> = []
        let unique = words.filter { seen.insert($0).inserted }
        return unique.isEmpty ? "any tool" : unique.joined(separator: ", ")
    }

    /// What claude does with `tool`, `nil` for a tool Drakkar has no words for.
    private static func toolWord(_ tool: String) -> String? {
        switch tool {
        case "ExitPlanMode": "approving a plan"
        case "EnterPlanMode": "entering plan mode"
        case "Edit", "Write", "MultiEdit", "NotebookEdit": "editing files"
        case "Bash": "running a command"
        case "Read": "reading a file"
        case "Glob", "Grep": "searching files"
        case "WebFetch", "WebSearch": "going to the web"
        case "Task", "Agent": "handing work to a subagent"
        case "TodoWrite": "updating the task list"
        default: nil
        }
    }

    /// The name of a role line's model in the Model menu; mid-sentence `same model`.
    package static func modelName(_ model: FlowRole.Model, inSentence: Bool = false) -> String {
        switch model {
        case .sameAsMain: inSentence ? "same model" : "Same as main"
        case .opus: "Opus"
        case .sonnet: "Sonnet"
        case .haiku: "Haiku"
        }
    }

    /// The title of the role line `id`, or the id when the flow has no such role.
    package static func roleTitle(_ id: String, in flow: Flow) -> String {
        guard let line = flow.line(id), !line.title.isEmpty else { return id }
        return line.title
    }

    /// `when writing Swift` from `Writing Swift`.
    private static func whenPhrase(_ when: String) -> String {
        let text = firstLine(when)
        guard let first = text.first else { return "" }
        let second = text.dropFirst().first
        // An acronym such as "API changes" keeps its capitals.
        let lowered = second?.isUppercase == true ? String(first) : first.lowercased()
        return "when " + lowered + text.dropFirst()
    }

    private static func firstLine(_ text: String) -> String {
        String(text.split(separator: "\n", omittingEmptySubsequences: true).first ?? "")
            .trimmingCharacters(in: .whitespaces)
    }

    /// The line's main text in one line, for the History menu: the rule, the command, the hook….
    package static func summary(of line: FlowLine) -> String {
        let text: String =
            switch line.kind {
            case .rule(let text), .ruleWhenFits(_, let text): text
            case .skill(let skill): skill.body.isEmpty ? skill.when : skill.body
            case .role(let role): role.instructions.isEmpty ? role.callItFor : role.instructions
            case .roleDone(let done): done.command
            case .messageCommand(let command): command.command
            case .toolCheck(let check): text(of: check.action)
            case .finishCheck(let check): text(of: check.action)
            case .rawHook(let hook): hook.handler
            case .plugin(let name): name
            }
        let summary = firstLine(text)
        return summary.isEmpty ? line.title : summary
    }

    private static func text(of action: FlowCheckAction) -> String {
        switch action {
        case .command(let text), .reminder(let text): text
        }
    }

    private static func text(of action: FlowFinishCheck.Action) -> String {
        switch action {
        case .command(let text), .reminder(let text), .handTo(_, let text): text
        }
    }

    // MARK: - New lines

    /// An empty line of `addition` with `id`, as + Add opens it.
    package static func blank(_ addition: FlowAddition, id: String) -> FlowLine {
        let kind: FlowLine.Kind =
            switch addition {
            case .rule: .rule(text: "")
            case .ruleWhenFits: .ruleWhenFits(when: "", text: "")
            case .skill: .skill(FlowSkill(name: id, when: "", body: ""))
            case .messageCommand: .messageCommand(FlowCommand(command: "", timeLimit: .seconds(10)))
            case .role: .role(FlowRole(callItFor: "", instructions: ""))
            case .finishCheck:
                .finishCheck(FlowFinishCheck(condition: .filesChanged, action: .command(""), timeLimit: .seconds(300)))
            case .toolCheck:
                .toolCheck(
                    FlowToolCheck(timing: .after, tools: "Edit, Write", action: .command(""), timeLimit: .seconds(60))
                )
            case .rawHook:
                .rawHook(FlowRawHook(event: "SessionStart", handler: #"{ "type": "command", "command": "" }"#))
            }
        return FlowLine(id: id, title: "", kind: kind)
    }

    /// The new line `draft` with its file name: made from its title, unique in `flow`.
    ///
    /// A skill's name follows the file name, so its folder in the plugin is unique too.
    package static func named(_ draft: FlowLine, addition: FlowAddition, in flow: Flow) -> FlowLine {
        let id = FlowSlug.make(from: draft.title, taken: Set(flow.lines.map(\.id)), fallback: addition.fallbackID)
        return renamed(draft, to: id)
    }

    /// `line` with file name `id`; a skill's name follows it.
    package static func renamed(_ line: FlowLine, to id: String) -> FlowLine {
        var line = line
        line.id = id
        if case .skill(var skill) = line.kind {
            skill.name = id
            line.kind = .skill(skill)
        }
        return line
    }

    /// Whether a save from the page allows `line` to run.
    ///
    /// Only when the user made it or changed what it runs (command, hook, event, matcher, tools,
    /// role); its name, switch, time limit or a reminder leave a line that waits for Allow waiting.
    /// A line waiting for Allow is allowed only by a rewrite of the one field that shows all it
    /// runs — its command, hook or skill text: a new When, Tools, Event or Matcher would run
    /// claude's command unseen, and a skill with an executable file waits for Allow itself.
    ///
    /// - Parameters:
    ///   - line: The line as saved.
    ///   - old: The line it replaces; `nil` for a line the user made.
    ///   - flow: The flow's slug.
    ///   - wasWaiting: Whether `old` waits for Allow.
    /// - Returns: Whether the save approves what `line` runs.
    package static func approves(
        _ line: FlowLine,
        replacing old: FlowLine?,
        inFlow flow: String,
        wasWaiting: Bool
    ) -> Bool {
        guard let old else { return true }
        guard old.approvalText(inFlow: flow) != line.approvalText(inFlow: flow) else { return false }
        guard wasWaiting else { return true }
        guard let field = runningField(of: line) else { return false }
        return field != runningField(of: old)
    }

    /// Whether Revert allows `line`, the line as it was when opened, to run: as a save does, but never
    /// a line that was waiting for Allow then, so undoing an edit cannot approve claude's command.
    package static func revertApproves(
        _ line: FlowLine,
        replacing old: FlowLine?,
        inFlow flow: String,
        wasWaiting: Bool
    ) -> Bool {
        !wasWaiting && approves(line, replacing: old, inFlow: flow, wasWaiting: false)
    }

    /// The failed change `action` (`save`, `allow`) of line `id`, in words, with the file to reveal.
    package static func problem(
        _ error: any Error,
        action: String,
        line id: String,
        flowsFolder: URL?
    ) -> FlowProblem {
        let message: String
        var file: URL?
        switch error as? FlowStoreError {
        case .noSuchFlow(let flow): message = "the flow \(flow) is gone"
        case .noSuchLine(_, let line): message = "\(line) is no longer in the flow"
        case .invalidLineID(let line): message = "“\(line)” cannot be a file name"
        case .emptyName: message = "the name is empty"
        case .brokenManifest(let flow):
            message = "\(flow)/\(FlowFile.manifestName) cannot be read; fix it first"
            file = flowsFolder?.appending(path: flow).appending(path: FlowFile.manifestName)
        case .writeFailed(let path, let reason):
            message = reason
            file = URL(filePath: path)
        case .changedSince: message = "it changed since it was shown; look at it again"
        case .invalidFilePath, .fileTaken, .noSuchFile: message = fileProblem(error)
        case nil: message = error.localizedDescription
        }
        return FlowProblem(line: id, text: "Couldn’t \(action): \(message)", file: file)
    }

    /// A failed change of a file of a skill folder, in words.
    private static func fileProblem(_ error: any Error) -> String {
        switch error as? FlowStoreError {
        case .invalidFilePath(let path): "“\(path)” cannot be a file of the skill"
        case .fileTaken(let path): "the skill already has \(path)"
        case .noSuchFile(_, _, let path): "\(path) is no longer in the skill"
        default: error.localizedDescription
        }
    }

    // MARK: - Fields

    /// `10 s`, `1 min`, `90 s`.
    package static func timeLimitText(_ limit: Duration) -> String {
        let seconds = limit.components.seconds
        return seconds >= 60 && seconds % 60 == 0 ? "\(seconds / 60) min" : "\(seconds) s"
    }

    /// The time limits the line's menu offers, its own among them.
    package static func timeLimits(for line: FlowLine, current: Duration) -> [Duration] {
        let offered: [Duration] =
            if case .messageCommand = line.kind {
                [.seconds(10), .seconds(60), .seconds(300)]
            } else {
                [.seconds(60), .seconds(300), .seconds(600), .seconds(1800)]
            }
        return offered.contains(current) ? offered : (offered + [current]).sorted()
    }

    /// Every Claude Code hook event, for Other hooks; `event` comes first when it is not among them.
    package static func hookEvents(with event: String) -> [String] {
        hookEvents.contains(event) || event.isEmpty ? hookEvents : [event] + hookEvents
    }

    /// Events Drakkar hooks itself to run workspaces; another hook there would fight it.
    package static let drakkarEvents: Set<String> = ["WorktreeCreate", "WorktreeRemove"]

    private static let hookEvents = [
        "SessionStart", "UserPromptSubmit", "UserPromptExpansion", "PreToolUse", "PermissionRequest",
        "PermissionDenied", "PostToolUse", "PostToolUseFailure", "PostToolBatch", "Notification", "SubagentStart",
        "SubagentStop", "Stop", "StopFailure", "PreCompact", "PostCompact", "InstructionsLoaded", "ConfigChange",
        "CwdChanged", "FileChanged", "PreModelSwitch", "PostModelSwitch", "TaskCreated", "TaskCompleted",
        "TeammateIdle", "Elicitation", "ElicitationResult", "WorktreeCreate", "WorktreeRemove", "SessionEnd",
    ]

    /// The History entry of an earlier text of line `id`.
    static func entry(_ version: FlowLineVersion, id: String) -> FlowHistoryEntry {
        FlowHistoryEntry(
            line: try? FlowFile.parseLine(version.text, id: id),
            date: stampFormat.date(from: version.stamp),
            changedBy: version.changedBy
        )
    }

    /// The History entry of an earlier text of a file of a skill folder.
    static func fileEntry(_ version: FlowLineVersion) -> FlowFileHistoryEntry {
        FlowFileHistoryEntry(text: version.text, date: stampFormat.date(from: version.stamp), changedBy: version.changedBy)
    }

    private static let stampFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return format
    }()

    // MARK: - Flows

    /// The flows in list order: the default first, then the rest by name.
    package static func ordered(_ flows: [Flow], default slug: String?) -> [Flow] {
        flows.filter { $0.slug == slug } + flows.filter { $0.slug != slug }
    }

    /// `name`, or `name 2`, `name 3`… when a flow already has it.
    package static func unusedName(_ name: String, among flows: [Flow]) -> String {
        let taken = Set(flows.map { $0.name.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var number = 2
        while taken.contains("\(name) \(number)".lowercased()) {
            number += 1
        }
        return "\(name) \(number)"
    }

    /// The note under a flow's name in the list.
    ///
    /// The default flow covers every project but the ones with a flow of their own (`elsewhere`);
    /// the ★ already marks it, so the note says who it reaches. Other flows: their projects,
    /// `not used`, or `empty` when no line does anything.
    package static func listNote(of flow: Flow, isDefault: Bool, projects: [String], elsewhere: [String] = []) -> String
    {
        if isDefault {
            return elsewhere.isEmpty ? "all projects" : "all projects except " + elsewhere.joined(separator: ", ")
        }
        if !projects.isEmpty { return projects.joined(separator: ", ") }
        return flow.lines.contains(where: flow.isActive) ? "not used" : "empty"
    }

    /// The detail of a line waiting for Allow: `waiting for Allow` for one an agent added, who added it
    /// not being shown, or `imported · …`, `runs a command · …`, `changed outside Drakkar · …`.
    ///
    /// - Parameter reason: Why it waits, from ``FlowsStore/waitReason(of:in:)``.
    /// - Returns: The detail shown right of the line.
    package static func waitingText(_ reason: FlowWaitReason) -> String {
        let waiting = "waiting for Allow"
        let why =
            switch reason {
            case .added: ""
            case .imported: "imported"
            case .runsCommand: "runs a command"
            case .runsScript: "runs a script"
            case .outside: "changed outside Drakkar"
            }
        return why.isEmpty ? waiting : why + " · " + waiting
    }

    /// The files left out of the skill folder of `line` in `flow`, wherever the folder is:
    /// `skipped: notes.md (a symlink)`.
    package static func skipped(_ line: FlowLine, in flow: Flow, issues: [FlowIssue]) -> [String] {
        let folder = "\(flow.slug)/\(flow.itemPath(of: line))"
        return issues.filter { $0.isSkippedFile && $0.file == folder }.map(\.message)
    }

    /// What a waiting skill or "when the task fits" rule runs, shown in the open line:
    /// `Runs: scripts/collect.sh (executable) · !`git log``; `nil` for other lines.
    package static func runsText(of line: FlowLine) -> String? {
        let runs = line.runsByItself
        return runs.isEmpty ? nil : "Runs: " + runs.joined(separator: " · ")
    }

    /// The files of a skill folder for its Files field: `SKILL.md, scripts/collect.sh, template.md`,
    /// the first `limit` of them, then `+N more`.
    package static func skillFilesText(_ skill: FlowSkill, limit: Int = 5) -> String {
        let paths = [FlowFile.skillFileName] + skill.files.map(\.path)
        let shown = paths.prefix(limit).joined(separator: ", ")
        return paths.count > limit ? "\(shown) +\(paths.count - limit) more" : shown
    }

    /// The tooltip of a waiting line's switch: `Allow it first` for one an agent added, who added it not
    /// being shown, or `Allow it first: it runs a command`.
    package static func waitingSwitchHelp(_ reason: FlowWaitReason) -> String {
        let why: String? =
            switch reason {
            case .added: nil
            case .imported: "it was imported and runs something"
            case .runsCommand: "it runs a command"
            case .runsScript: "it runs a script"
            case .outside: "it was changed outside Drakkar"
            }
        return why.map { "Allow it first: " + $0 } ?? "Allow it first"
    }

    /// The footnote under the Projects… list of the default flow or of another one.
    package static func projectsFootnote(isDefault: Bool) -> String {
        isDefault
            ? "Default reaches every project without its own flow. A tick here takes a project back from its own flow."
            : "A project has one flow. Ticked — it uses this one; unticked — back to the default."
    }

    /// Where the flow is used, under its name.
    package static func usedText(isDefault: Bool, projects: [String]) -> String {
        if isDefault {
            let own = projects.isEmpty ? "" : ", and " + projects.joined(separator: ", ")
            return "★ Default: every project without its own flow\(own)."
        }
        return projects.isEmpty ? "No project uses it yet." : "Used by \(projects.joined(separator: ", "))."
    }

    /// The broken files shown under the head of `flow`: its own and those of no flow at all.
    package static func issues(_ issues: [FlowIssue], of flow: String, flows: [Flow]) -> [FlowIssue] {
        let slugs = Set(flows.map(\.slug))
        return issues.filter { issue in
            let folder = issue.file.split(separator: "/").first.map(String.init) ?? issue.file
            return folder == flow || !slugs.contains(folder)
        }
    }
}
