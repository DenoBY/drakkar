import DrakkarModel

/// A wider leave Claude Code proposes with an ask (`permission_suggestions`), given back to it exactly as it came.
struct ClaudeSuggestion: Sendable, Hashable {
    let shown: PendingAsk.Suggestion
    let update: JSONValue

    var id: String { shown.id }

    /// `nil` for one whose words would not say all it allows.
    init?(id: String, _ update: JSONValue) {
        guard let title = Self.title(of: update) else { return nil }
        shown = PendingAsk.Suggestion(id: id, title: VisibleText.of(title))
        self.update = update
    }

    private static func title(of update: JSONValue) -> String? {
        let destination = update["destination"]?.stringValue
        switch update["type"]?.stringValue {
        case "setMode":
            guard update["mode"]?.stringValue == ClaudePermissionMode.acceptEdits.argument, destination == "session"
            else { return nil }
            return "Allow all edits in this session"
        case "addRules":
            guard update["behavior"]?.stringValue == "allow", let rules = named(update["rules"], rule) else {
                return nil
            }
            return title(allowing: rules, in: destination)
        case "addDirectories":
            guard let folders = named(update["directories"], \.stringValue) else { return nil }
            return title(allowing: "access to \(folders)", in: destination)
        default:
            return nil
        }
    }

    private static func title(allowing what: String, in destination: String?) -> String? {
        switch destination {
        case "session": "Allow \(what) in this session"
        case "localSettings", "projectSettings": "Always allow \(what) in this project"
        case "userSettings": "Always allow \(what) in all projects"
        default: nil
        }
    }

    private static func named(_ list: JSONValue?, _ name: (JSONValue) -> String?) -> String? {
        guard let list = list?.arrayValue, !list.isEmpty else { return nil }
        let names = list.compactMap(name)
        return names.count == list.count ? names.joined(separator: ", ") : nil
    }

    private static func rule(_ rule: JSONValue) -> String? {
        guard let tool = rule["toolName"]?.stringValue, !tool.isEmpty else { return nil }
        guard let content = rule["ruleContent"] else { return MCPToolName.titleOrName(of: tool) }
        guard let what = content.stringValue, !what.isEmpty else { return nil }
        return tool == "Bash" ? what : "\(tool)(\(what))"
    }
}
