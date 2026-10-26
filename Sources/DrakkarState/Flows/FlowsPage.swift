import DrakkarCore
import DrakkarServices
import Foundation

/// A kind of line the page's + Add menu creates, empty and selected, in the menu's order.
package enum FlowAddition: CaseIterable, Sendable, Hashable {
    case rule, ruleWhenFits, skill, role, toolCheck, finishCheck, messageCommand, rawHook

    /// The menu item's words, the kind's own name.
    package var label: String {
        FlowsPage.kindLabel(of: FlowsPage.blank(self, id: fallbackID))
    }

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

    /// What set `id` of `flow` holds, in words: `1 skill · 1 check · 1 command`, or `empty`.
    package static func summary(ofSet id: String, in flow: Flow) -> String {
        summary(counting: flow.lines.filter { flow.setOf($0) == id }.compactMap(noun(of:)))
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

    /// The name of a role line's model in the Model menu.
    package static func modelName(_ model: FlowRole.Model) -> String {
        switch model {
        case .sameAsMain: "Same as main"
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

    static func text(of action: FlowCheckAction) -> String {
        switch action {
        case .command(let text), .reminder(let text): text
        }
    }

    static func text(of action: FlowFinishCheck.Action) -> String {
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
        FlowFileHistoryEntry(
            text: version.text,
            date: stampFormat.date(from: version.stamp),
            changedBy: version.changedBy
        )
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

    /// The broken files shown under the head of `flow`: its own and those of no flow at all.
    package static func issues(_ issues: [FlowIssue], of flow: String, flows: [Flow]) -> [FlowIssue] {
        let slugs = Set(flows.map(\.slug))
        return issues.filter { issue in
            let folder = issue.file.split(separator: "/").first.map(String.init) ?? issue.file
            return folder == flow || !slugs.contains(folder)
        }
    }
}
