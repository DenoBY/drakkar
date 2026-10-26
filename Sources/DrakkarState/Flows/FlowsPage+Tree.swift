import DrakkarCore
import DrakkarServices
import Foundation

/// What is picked in the tree of Settings › Flows; the right of the page shows it.
package enum FlowSelection: Sendable, Hashable {
    case set(String)
    /// A line by id, skills and roles among them.
    case line(String)
    /// A plugin line by id.
    case plugin(String)
    /// A skill, agent or hook of an imported plugin, read only: the plugin line and the entry's
    /// ``FlowPluginEntry/id``.
    case pluginItem(plugin: String, item: String)
    /// A file of a skill folder, `SKILL.md` among them.
    case file(line: String, path: String)

    /// The id of its row in the tree, unique in the flow.
    package var key: String {
        switch self {
        case .set(let id): "set/" + id
        case .line(let id): "line/" + id
        case .plugin(let id): "plugin/" + id
        case .pluginItem(let plugin, let item): "item/\(plugin)/\(item)"
        case .file(let line, let path): "file/\(line)/\(path)"
        }
    }

    /// The line it is or whose file it is; `nil` for a set or a plugin.
    package var line: String? {
        switch self {
        case .line(let id), .file(let id, _): id
        case .set, .plugin, .pluginItem: nil
        }
    }

    /// The same pick with line `old` named `new`, as a new line gets its id on its first save.
    func renaming(line old: String, to new: String) -> FlowSelection {
        switch self {
        case .line(old): .line(new)
        case .file(old, let path): .file(line: new, path: path)
        default: self
        }
    }
}

/// The checkbox of a row of the tree.
package enum FlowTreeCheck: Sendable, Hashable {
    case on
    case off
    /// On, but its set or role is off, so it does nothing: a grey tick that comes back with them.
    case held
    /// Waiting for Allow: it can't be turned on or off until then.
    case waiting
}

/// A skill, agent or hook an imported plugin holds: a read-only row under the plugin.
package struct FlowPluginEntry: Sendable, Hashable, Identifiable {
    package enum Kind: String, Sendable, Hashable {
        case skill, role, hook
    }

    package var kind: Kind
    /// The skill's or agent's name; a hook's event and matcher.
    package var name: String
    /// What it is for; for a hook when it runs and its command.
    package var detail: String
    /// The hook itself, for a hook.
    package var hook: FlowPluginHook?
    /// Unique among the plugin's entries: `skill:commits`, `role:linter`, `hook:0`.
    package var id: String
}

/// A row of the tree of Settings › Flows with the rows under it.
package struct FlowTreeNode: Sendable, Hashable, Identifiable {
    package enum Item: Sendable, Hashable {
        case set(FlowSet)
        case line(FlowLine)
        /// A plugin line, with whether it loads; `nil` before the imported plugins are read.
        case plugin(FlowLine, FlowPluginStatus?)
        case pluginItem(FlowPluginEntry)
        /// A file of a skill folder: the skill and the file's path in it.
        case file(FlowLine, path: String)
    }

    package var item: Item
    package var selection: FlowSelection
    package var name: String
    /// Under the name: when it acts in plain words, `waits for Allow`, or why a plugin does not load;
    /// empty for none.
    package var when: String
    /// True when ``when`` says it waits for Allow.
    package var isWaiting = false
    /// Greyed: it does nothing, being off itself or in a set, role or plugin that is off.
    package var isOff = false
    /// `nil` for a row without a checkbox: a plugin's entry, a file.
    package var check: FlowTreeCheck?
    /// The tag after a plugin's name: `plugin · git`.
    package var tag: String?
    /// True for a file of a skill folder that runs as a command.
    package var isExecutable = false
    package var children: [FlowTreeNode] = []

    package var id: String { selection.key }

    /// Whether it shows its rows until the user collapses it: everything but a plugin does.
    package var expandsByDefault: Bool {
        if case .plugin = item { return false }
        return true
    }

    /// Whether the row with ``FlowSelection/key`` `key` is under it, at any depth.
    package func holds(_ key: String) -> Bool {
        children.contains { $0.id == key || $0.holds(key) }
    }

    /// Depth first, itself before its rows.
    package var flattened: [FlowTreeNode] {
        [self] + children.flatMap(\.flattened)
    }
}

extension FlowsPage {
    /// The tree of `flow`, top to bottom: sets with their lines, then plugins with what they hold,
    /// then the lines in no set.
    ///
    /// Lines go by kind — rules, skills, roles, commands on each message, checks, hooks — and keep
    /// the flow's order within a kind. A skill folder holds its files, `SKILL.md` first; a role holds
    /// its "when it finishes" lines, which follow it into its set; one whose role is gone sits at the
    /// top level after the roles. A line naming a set the flow lacks is at the top level, greyed.
    ///
    /// - Parameters:
    ///   - flow: The flow, a new line or set not saved yet included.
    ///   - waiting: Ids of the lines waiting for Allow.
    ///   - plugins: The status of each plugin line, by line id.
    /// - Returns: The top-level rows.
    package static func tree(
        of flow: Flow,
        waiting: Set<String> = [],
        plugins: [String: FlowPluginStatus] = [:]
    ) -> [FlowTreeNode] {
        let known = Set(flow.sets.map(\.id))
        let roles = Set(
            flow.lines.compactMap { line -> String? in
                if case .role = line.kind { return line.id }
                return nil
            }
        )
        func isUnderRole(_ line: FlowLine) -> Bool {
            if case .roleDone(let done) = line.kind { return roles.contains(done.role) }
            return false
        }
        func rows(inSet set: String?) -> [FlowTreeNode] {
            let lines = flow.lines.filter { line in
                !line.isPlugin && !isUnderRole(line)
                    && flow.setOf(line).flatMap { known.contains($0) ? $0 : nil } == set
            }
            return byKind(lines).map { lineNode($0, in: flow, waiting: waiting) }
        }
        let sets = flow.sets.map { set in
            FlowTreeNode(
                item: .set(set),
                selection: .set(set.id),
                name: set.name,
                when: "",
                isOff: !set.enabled,
                check: set.enabled ? .on : .off,
                children: rows(inSet: set.id)
            )
        }
        let pluginRows = flow.lines.filter(\.isPlugin).map { pluginNode($0, status: plugins[$0.id]) }
        return sets + pluginRows + rows(inSet: nil)
    }

    /// `lines` in tree order: by kind, in their own order within a kind.
    private static func byKind(_ lines: [FlowLine]) -> [FlowLine] {
        lines.enumerated()
            .sorted { (treeOrder(of: $0.element), $0.offset) < (treeOrder(of: $1.element), $1.offset) }
            .map(\.element)
    }

    private static func treeOrder(of line: FlowLine) -> Int {
        switch line.kind {
        case .rule: 0
        case .ruleWhenFits: 1
        case .skill: 2
        case .role: 3
        case .roleDone: 4
        case .messageCommand: 5
        case .toolCheck: 6
        case .finishCheck: 7
        case .rawHook: 8
        case .plugin: 9
        }
    }

    private static func lineNode(_ line: FlowLine, in flow: Flow, waiting: Set<String>) -> FlowTreeNode {
        let isWaiting = waiting.contains(line.id)
        let isActive = flow.isActive(line)
        var children: [FlowTreeNode] = []
        switch line.kind {
        case .skill(let skill) where skill.isFolder:
            let main = FlowTreeNode(
                item: .file(line, path: FlowFile.skillFileName),
                selection: .file(line: line.id, path: FlowFile.skillFileName),
                name: FlowFile.skillFileName,
                when: "",
                isOff: !isActive
            )
            children =
                [main]
                + skill.files.map { file in
                    FlowTreeNode(
                        item: .file(line, path: file.path),
                        selection: .file(line: line.id, path: file.path),
                        name: file.path,
                        when: "",
                        isOff: !isActive,
                        isExecutable: file.executable
                    )
                }
        case .role:
            children = flow.lines.filter { child in
                if case .roleDone(let done) = child.kind { return done.role == line.id }
                return false
            }
            .map { lineNode($0, in: flow, waiting: waiting) }
        default:
            break
        }
        return FlowTreeNode(
            item: .line(line),
            selection: .line(line.id),
            name: treeName(of: line),
            when: isWaiting ? "waits for Allow" : when(of: line, in: flow),
            isWaiting: isWaiting,
            isOff: !isActive,
            check: isWaiting ? .waiting : !line.enabled ? .off : isActive ? .on : .held,
            children: children
        )
    }

    /// A line's name in the tree; `Untitled` for one without a title.
    private static func treeName(of line: FlowLine) -> String {
        guard line.title.isEmpty else { return line.title }
        if case .roleDone = line.kind { return "When it finishes" }
        return "Untitled"
    }

    private static func pluginNode(_ line: FlowLine, status: FlowPluginStatus?) -> FlowTreeNode {
        var when = ""
        var isWaiting = false
        switch status {
        case .waitingForAllow(let plugin):
            isWaiting = true
            // A copy allowed before still loads: the newer one is an update.
            when = plugin.loadedFolder == nil ? "waits for Allow" : "updated · waits for Allow"
        case .loads, nil:
            break
        case let other?:
            when = pluginDetail(other)
        }
        let entries = status?.plugin.map { pluginEntries($0.contents) } ?? []
        return FlowTreeNode(
            item: .plugin(line, status),
            selection: .plugin(line.id),
            name: status?.plugin?.contents.name ?? line.title,
            when: when,
            isWaiting: isWaiting,
            isOff: !line.enabled,
            check: isWaiting ? .waiting : line.enabled ? .on : .off,
            tag: pluginTag(status),
            children: entries.map { entry in
                FlowTreeNode(
                    item: .pluginItem(entry),
                    selection: .pluginItem(plugin: line.id, item: entry.id),
                    name: entry.name,
                    when: entry.detail,
                    isOff: !line.enabled
                )
            }
        )
    }

    /// What an imported plugin holds as rows of the tree: skills, agents as roles, hooks.
    package static func pluginEntries(_ contents: FlowPluginContents) -> [FlowPluginEntry] {
        let skills = contents.skills.map {
            FlowPluginEntry(kind: .skill, name: $0.name, detail: $0.description, id: "skill:" + $0.name)
        }
        let roles = contents.agents.map {
            FlowPluginEntry(kind: .role, name: $0.name, detail: $0.description, id: "role:" + $0.name)
        }
        let hooks = contents.hooks.enumerated().map { index, hook in
            FlowPluginEntry(
                kind: .hook,
                name: hook.matcher.isEmpty ? hook.event : "\(hook.event) · \(hook.matcher)",
                detail: "\(hookWhen(hook)): \(hook.handler)",
                hook: hook,
                id: "hook:\(index)"
            )
        }
        return skills + roles + hooks
    }

    // MARK: - When

    /// When `line` acts, in plain words, under its name in the tree: `always`, `before plan approval`,
    /// `when Worker finishes`, `at session end`; empty for a plugin.
    package static func when(of line: FlowLine, in flow: Flow) -> String {
        switch line.kind {
        case .rule: "always"
        case .ruleWhenFits: "when it fits"
        case .skill: "Claude loads it"
        case .role: "claude hands work to it"
        case .roleDone(let done): "when \(roleTitle(done.role, in: flow)) finishes"
        case .messageCommand: "on each message"
        case .toolCheck(let check): "\(timingWord(check.timing)) \(toolPhrase(check.tools))"
        case .finishCheck(let check): finishWhen(check, in: flow)
        case .rawHook(let hook): eventPhrase(hook.event) ?? hook.event
        case .plugin: ""
        }
    }

    /// When a plugin's entry acts, in plain words: `Claude loads it`, `after Edit, Write`.
    package static func when(of entry: FlowPluginEntry) -> String {
        switch entry.kind {
        case .skill: "Claude loads it"
        case .role: "claude hands work to it"
        case .hook: entry.hook.map(hookWhen) ?? entry.name
        }
    }

    /// A Claude Code hook event in plain words, such as `at session end`; `nil` for one without.
    package static func eventPhrase(_ event: String) -> String? {
        switch event {
        case "SessionStart": "at session start"
        case "SessionEnd": "at session end"
        case "UserPromptSubmit": "on each message"
        case "PreToolUse": "before a tool"
        case "PostToolUse": "after a tool"
        case "Stop": "before finishing a reply"
        case "SubagentStop": "when a subagent finishes"
        case "PreCompact": "before compaction"
        case "Notification": "on a notification"
        default: nil
        }
    }

    private static func timingWord(_ timing: FlowToolCheck.Timing) -> String {
        switch timing {
        case .before: "before"
        case .after: "after"
        case .afterFailure: "after failed"
        }
    }

    /// The tools of a tool check for the tree: `plan approval`, `Edit, Write`, the first two then `…`;
    /// `any tool` for none.
    private static func toolPhrase(_ tools: String) -> String {
        let names = tools.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return "any tool" }
        if names.contains("ExitPlanMode") { return "plan approval" }
        return names.prefix(2).joined(separator: ", ") + (names.count > 2 ? "…" : "")
    }

    private static func finishWhen(_ check: FlowFinishCheck, in flow: Flow) -> String {
        guard case .handTo(let role, _) = check.action else { return "before finishing a reply" }
        return "before finishing · hands to \(roleTitle(role, in: flow))"
    }

    /// A plugin hook's moment: a tool hook with a matcher names its tools, `after Edit, Write`.
    private static func hookWhen(_ hook: FlowPluginHook) -> String {
        let tools = hook.matcher.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
        switch hook.event {
        case "PreToolUse" where !tools.isEmpty: return "before \(tools)"
        case "PostToolUse" where !tools.isEmpty: return "after \(tools)"
        case "PostToolUseFailure" where !tools.isEmpty: return "after failed \(tools)"
        default: return eventPhrase(hook.event) ?? hook.event
        }
    }
}

extension FlowLine {
    /// Whether the line loads an imported plugin.
    var isPlugin: Bool {
        if case .plugin = kind { return true }
        return false
    }
}
