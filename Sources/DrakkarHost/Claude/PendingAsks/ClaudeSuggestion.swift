import DrakkarModel

struct ClaudeSuggestion: Sendable, Hashable {
    let shown: PendingAsk.Suggestion
    let updates: [JSONValue]

    var id: String { shown.id }

    private init(shown: PendingAsk.Suggestion, updates: [JSONValue]) {
        self.shown = shown
        self.updates = updates
    }

    static func all(
        _ given: [JSONValue],
        for tool: String,
        in folder: String?,
        mode: String?
    ) -> [ClaudeSuggestion] {
        [
            proposed(given, for: tool, in: folder),
            tool == bash && mode != ClaudePermissionMode.auto.argument ? toAuto : nil,
        ].compactMap(\.self)
    }

    private static let bash = "Bash"

    // Its hook never proposes auto mode; the window offers it for a command, and Claude Code ignores it where the
    // session has none (2.1.358).
    private static let toAuto = ClaudeSuggestion(
        shown: PendingAsk.Suggestion(id: "auto", title: "Yes, and switch to auto mode"),
        updates: [["type": "setMode", "mode": "auto", "destination": "session"]]
    )

    /// `nil` for one whose words would not say all it allows.
    private static func proposed(_ given: [JSONValue], for tool: String, in folder: String?) -> ClaudeSuggestion? {
        // For a command the window neither names nor sets a mode it was given (2.1.358).
        let updates = tool == bash ? given.filter { $0["type"] != "setMode" } : given
        let read = updates.map(ClaudeLeave.all)
        let leaves = read.compactMap(\.self).flatMap(\.self)
        let namesOnlyThisTool = leaves.allSatisfy { if case .tool(let named) = $0.what { named == tool } else { true } }
        guard !leaves.isEmpty, read.allSatisfy({ $0 != nil }), namesOnlyThisTool else { return nil }
        let words = tool == bash ? ofCommand(leaves, in: folder) : sentences(leaves)
        let scopes = Set(leaves.map(\.scope))
        return words.map { title in
            ClaudeSuggestion(
                shown: PendingAsk.Suggestion(
                    id: "0",
                    title: VisibleText.of(title),
                    items: leaves.map { VisibleText.of($0.item) },
                    scope: scopes.count == 1 ? scopes.first?.item : nil
                ),
                updates: updates
            )
        }
    }

    private static func ofCommand(_ leaves: [ClaudeLeave], in folder: String?) -> String? {
        guard let scope = leaves.first?.scope, leaves.allSatisfy({ $0.scope == scope }) else { return nil }
        let commands = leaves.compactMap {
            if case .command(let line) = $0.what { ClaudeLeave.quoted(line) } else { nil }
        }
        let folders = leaves.compactMap(\.folder)
        guard commands.count + folders.count == leaves.count else { return nil }
        let places = list(folders)
        let everywhere = scope == .userSettings ? " \(scope.words)" : nil
        switch (folders.isEmpty, commands.count) {
        case (true, 1): return "Yes, and don't ask again for: \(commands[0])"
        case (true, _):
            return "Yes, and don't ask again for \(list(commands)) commands"
                + (everywhere ?? folder.map { " in \($0)" } ?? "")
        case (false, 0):
            let onlyReads = leaves.allSatisfy { if case .reading = $0.what { true } else { false } }
            let allows = onlyReads ? "Yes, allow reading from" : "Yes, and always allow access to"
            return "\(allows) \(places)\(everywhere ?? " from this project")"
        case (false, 1): return "Yes, and allow access to \(places) and \(commands[0]) commands"
        case (false, _): return "Yes, and allow \(places) access and \(list(commands)) commands"
        }
    }

    private static func sentences(_ leaves: [ClaudeLeave]) -> String {
        var said: [(kind: ClaudeLeave, folders: [String])] = []
        for leave in leaves {
            guard let folder = leave.folder else {
                said.append((leave, []))
                continue
            }
            let place = said.firstIndex { $0.kind.isAbout(leave) }
            if let place { said[place].folders.append(folder) } else { said.append((leave, [folder])) }
        }
        return said.map { $0.kind.sentence(of: list($0.folders)) }.joined(separator: "; ")
    }

    private static func list(_ words: [String]) -> String {
        guard words.count > 2 else { return words.joined(separator: " and ") }
        return words.dropLast().joined(separator: ", ") + ", and " + (words.last ?? "")
    }
}

private struct ClaudeLeave: Hashable {
    enum What: Hashable {
        case acceptEdits
        case access(String)
        case reading(String)
        case command(String)
        case tool(String)
        case rule(String)
    }

    enum Scope: String {
        case session
        case localSettings
        case projectSettings
        case userSettings

        var words: String {
            switch self {
            case .session: "for this session"
            case .localSettings, .projectSettings: "in this project"
            case .userSettings: "in all projects"
            }
        }

        var item: String { words.prefix(1).uppercased() + words.dropFirst() }
    }

    let what: What
    let scope: Scope

    var folder: String? {
        switch what {
        case .access(let folder), .reading(let folder): folder
        default: nil
        }
    }

    func isAbout(_ other: ClaudeLeave) -> Bool {
        switch (what, other.what) {
        case (.access, .access), (.reading, .reading): scope == other.scope
        default: false
        }
    }

    var item: String {
        switch what {
        case .acceptEdits: "Accept edits (auto-approve file edits and common file commands)"
        case .access(let folder): "Access to \(folder)"
        case .reading(let folder): "Reading from \(folder)"
        case .command(let rule), .tool(let rule), .rule(let rule): rule
        }
    }

    func sentence(of folders: String) -> String {
        switch what {
        case .acceptEdits:
            "Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session"
        case .access: "Yes, and always allow access to \(folders) \(scope.words)"
        case .reading:
            "Yes, allow reading from \(folders) \(scope == .session ? "during this session" : scope.words)"
        case .command(let line): "Yes, and don't ask again for: \(Self.quoted(line)) \(scope.words)"
        case .tool: "Yes, and don't ask again for this tool \(scope.words)"
        case .rule(let rule): "Yes, and don't ask again for \(rule) \(scope.words)"
        }
    }

    static func all(in update: JSONValue) -> [ClaudeLeave]? {
        guard let scope = update["destination"]?.stringValue.flatMap(Scope.init) else { return nil }
        let allowed: [What?]
        switch update["type"]?.stringValue {
        case "setMode":
            let isAcceptEdits = update["mode"]?.stringValue == ClaudePermissionMode.acceptEdits.argument
            allowed = [isAcceptEdits && scope == .session ? .acceptEdits : nil]
        case "addRules" where update["behavior"] == "allow":
            allowed = (update["rules"]?.arrayValue ?? []).map(of)
        case "addDirectories":
            allowed = (update["directories"]?.arrayValue ?? []).map { $0.stringValue.map(What.access) }
        default:
            return nil
        }
        let known = allowed.compactMap(\.self)
        guard !known.isEmpty, known.count == allowed.count else { return nil }
        return known.map { ClaudeLeave(what: $0, scope: scope) }
    }

    private static func of(rule: JSONValue) -> What? {
        guard let tool = rule["toolName"]?.stringValue, !tool.isEmpty else { return nil }
        guard let content = rule["ruleContent"] else { return .tool(tool) }
        guard let text = content.stringValue, !text.isEmpty else { return nil }
        switch tool {
        case "Bash": return .command(text)
        case "WebFetch" where text.hasPrefix("domain:"): return .rule(String(text.dropFirst("domain:".count)))
        case "Read" where text.hasPrefix("//") && text.hasSuffix("/**"):
            let folder = text.dropFirst().dropLast("/**".count)
            return .reading(folder.isEmpty ? "/" : String(folder))
        default: return .rule("\(tool)(\(text))")
        }
    }

    static func quoted(_ line: String) -> String {
        guard line.contains("\"") else { return line }
        return "\"" + line.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }
}
