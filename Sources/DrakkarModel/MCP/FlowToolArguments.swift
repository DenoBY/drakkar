#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What is wrong with the arguments of a flow tool, in one sentence for the agent.
package struct FlowToolArgumentError: Error, Sendable, Hashable {
    package var message: String

    package init(_ message: String) {
        self.message = message
    }
}

/// The arguments of `flow_file_save`: one file of a line, and what `flow.json` says of the line.
package struct FlowFileArguments: Sendable, Hashable, Codable {
    /// The flow by id or name; `nil` for the caller's project flow.
    package var flow: String?
    /// The path in the flow of a line or of a file of its folder.
    package var path: String
    /// The file's whole text; `nil` keeps it.
    package var text: String?
    package var name: String?
    package var about: String?
    /// The group to put the line in; empty for none.
    package var group: String?
    package var enabled: Bool?

    package init(
        flow: String? = nil,
        path: String,
        text: String? = nil,
        name: String? = nil,
        about: String? = nil,
        group: String? = nil,
        enabled: Bool? = nil
    ) {
        self.flow = flow
        self.path = path
        self.text = text
        self.name = name
        self.about = about
        self.group = group
        self.enabled = enabled
    }

    /// Reads the arguments of a `flow_file_save` call.
    package static func parse(_ arguments: [String: JSONValue]) -> Result<FlowFileArguments, FlowToolArgumentError> {
        let known: Set = ["flow", "path", "text", "name", "about", "group", "enabled"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(FlowToolArgumentError("`\(unknown)` is not an argument of flow_file_save."))
        }
        do throws(FlowToolArgumentError) {
            var parsed = FlowFileArguments(path: try FlowToolArguments.required("path", in: arguments))
            parsed.flow = try FlowToolArguments.flow(arguments)
            parsed.text = try FlowToolArguments.string("text", in: arguments)
            parsed.name = try FlowToolArguments.string("name", in: arguments).flatMap(FlowToolArguments.trimmed)
            parsed.about = try FlowToolArguments.string("about", in: arguments).map(FlowToolArguments.oneLine)
            parsed.group = try FlowToolArguments.string("group", in: arguments)?.trimming(.whitespaces)
            parsed.enabled = try FlowToolArguments.flag("enabled", in: arguments)
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    /// The line these arguments make of `existing`, checked as Drakkar and the agent would read it.
    ///
    /// - Parameters:
    ///   - place: Where ``path`` leads.
    ///   - file: The file of the line's folder it names; `nil` for the file with the line's text.
    ///   - existing: The line there now, `nil` for a new one.
    ///   - groups: The groups of the flow.
    ///   - loading: What the agents run as they load a file.
    /// - Returns: The line.
    /// - Throws: `FlowToolArgumentError`, in one sentence for the agent.
    package func line(
        at place: FlowPlace,
        file: String?,
        replacing existing: FlowLine?,
        groups: [FlowGroup],
        loading: any FlowLoadCommands
    ) throws(FlowToolArgumentError) -> FlowLine {
        var line = if let existing { existing } else { try start(at: place, file: file) }
        line.title = name.map(FlowToolArguments.oneLine) ?? line.title
        line.about = about ?? line.about
        line.enabled = enabled ?? line.enabled
        if let group {
            guard group.isEmpty || groups.contains(where: { $0.id == group }) else {
                throw FlowToolArgumentError(
                    "The flow has no group \(group); flow_get lists its groups, flow_group_save creates one."
                )
            }
            line.group = group.isEmpty ? nil : group
        }
        if let text {
            if let file {
                let executable = line.file(file)?.executable ?? false
                line.put(FlowLineFile(path: file, data: Data(text.utf8), executable: executable))
            } else {
                line.text = text
                try Self.check(line, loading: loading)
            }
        } else if let file, line.file(file) == nil {
            throw FlowToolArgumentError("`text` is required for a new file.")
        }
        return line
    }

    /// The new line whose text these arguments bring.
    private func start(at place: FlowPlace, file: String?) throws(FlowToolArgumentError) -> FlowLine {
        guard file == nil else {
            throw FlowToolArgumentError("Save \(place.mainPath) first: it makes the line \(path) belongs to.")
        }
        guard let text, !text.trimming(.whitespacesAndNewlines).isEmpty else {
            throw FlowToolArgumentError("`text` is required for a new line.")
        }
        // The user reads these in the list, not the commands.
        if place.kind == .hook, name == nil || about?.isEmpty != false {
            throw FlowToolArgumentError(
                "`name` and `about` are required for new hooks: what they do, in plain words, for the user."
            )
        }
        return FlowLine(place, text: text)
    }

    private static func check(_ line: FlowLine, loading: any FlowLoadCommands) throws(FlowToolArgumentError) {
        switch line.kind {
        case .hook:
            do {
                _ = try FlowFile.hooks(in: line.text)
            } catch {
                throw FlowToolArgumentError("\(line.place.mainPath): \(error.message).")
            }
        case .skill:
            guard line.agent == nil else { return }
            if let field = SharedSkill.agentsOwn(in: line.text, loading: loading) {
                throw FlowToolArgumentError(
                    "\(line.place.mainPath) is for every agent, and \(field) is not in the standard skill format: "
                        + "leave it out, or save the skill in the folder of the agent it is for."
                )
            }
        case .rule, .subagent:
            break
        }
    }
}

/// The skill format every agent reads.
package enum SharedSkill {
    private static let fields: Set<String> = [
        "name", "description", "license", "compatibility", "metadata", "allowed-tools",
    ]

    /// What of the `SKILL.md` text `text` only one agent reads, such as `the field "model"`; `nil` for a standard skill.
    package static func agentsOwn(in text: String, loading: any FlowLoadCommands) -> String? {
        let header = Frontmatter.split(text).0
        if let field = header.keys.first(where: { !fields.contains($0) }) {
            return "the field \"\(field)\""
        }
        if !header.isPlain { return "a header that is not plain `key: value` lines between two `---`" }
        return loading.loadCommands(in: text).first.map { "the command \($0)" }
    }
}

/// The arguments of `flow_save`.
package struct FlowSaveArguments: Sendable, Hashable {
    package enum Action: String, Sendable, Hashable {
        case create, rename, duplicate
    }

    package var action: Action
    /// The flow to rename or duplicate, by id or name.
    package var flow: String?
    package var name: String

    package init(action: Action, flow: String? = nil, name: String) {
        self.action = action
        self.flow = flow
        self.name = name
    }

    /// Reads the arguments of a `flow_save` call.
    package static func parse(_ arguments: [String: JSONValue]) -> Result<FlowSaveArguments, FlowToolArgumentError> {
        guard let actionText = arguments["action"]?.stringValue, let action = Action(rawValue: actionText) else {
            return .failure(FlowToolArgumentError("`action` must be create, rename or duplicate."))
        }
        guard let name = FlowToolArguments.trimmed(arguments["name"]?.stringValue) else {
            return .failure(FlowToolArgumentError("`name` is required: the flow's name."))
        }
        let flow = FlowToolArguments.trimmed(arguments["flow"]?.stringValue)
        if action != .create, flow == nil {
            return .failure(FlowToolArgumentError("`flow` is required to \(action.rawValue) a flow."))
        }
        return .success(FlowSaveArguments(action: action, flow: action == .create ? nil : flow, name: name))
    }
}

/// The arguments of `flow_group_save`.
package struct FlowGroupArguments: Sendable, Hashable {
    /// The flow by id or name; `nil` for the caller's project flow.
    package var flow: String?
    /// The group to change; `nil` creates one.
    package var group: String?
    package var name: String?
    package var about: String?
    package var enabled: Bool?

    package init(
        flow: String? = nil,
        group: String? = nil,
        name: String? = nil,
        about: String? = nil,
        enabled: Bool? = nil
    ) {
        self.flow = flow
        self.group = group
        self.name = name
        self.about = about
        self.enabled = enabled
    }

    /// Reads the arguments of a `flow_group_save` call.
    package static func parse(_ arguments: [String: JSONValue]) -> Result<FlowGroupArguments, FlowToolArgumentError> {
        let known: Set = ["flow", "group", "name", "about", "enabled"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(FlowToolArgumentError("`\(unknown)` is not a field of a group."))
        }
        var parsed = FlowGroupArguments()
        do throws(FlowToolArgumentError) {
            parsed.flow = try FlowToolArguments.flow(arguments)
            parsed.group = try FlowToolArguments.string("group", in: arguments).flatMap(FlowToolArguments.trimmed)
            parsed.name = try FlowToolArguments.string("name", in: arguments).flatMap(FlowToolArguments.trimmed)
            parsed.about = try FlowToolArguments.string("about", in: arguments)?.trimming(.whitespacesAndNewlines)
            parsed.enabled = try FlowToolArguments.flag("enabled", in: arguments)
        } catch {
            return .failure(error)
        }
        if parsed.group == nil, parsed.name == nil {
            return .failure(FlowToolArgumentError("`name` is required for a new group; give `group` to change one."))
        }
        return .success(parsed)
    }
}

/// Reading the small arguments of the flow tools.
package enum FlowToolArguments {
    /// The `flow` argument; `nil` when it is absent or empty.
    ///
    /// - Throws: `FlowToolArgumentError` when it is not a string.
    package static func flow(_ arguments: [String: JSONValue]) throws(FlowToolArgumentError) -> String? {
        try string("flow", in: arguments).flatMap(trimmed)
    }

    /// The string argument `key`, `nil` when it is absent or null.
    static func string(_ key: String, in arguments: [String: JSONValue]) throws(FlowToolArgumentError) -> String? {
        guard let value = arguments[key], !value.isNull else { return nil }
        guard let string = value.stringValue else { throw FlowToolArgumentError("`\(key)` must be a string.") }
        return string
    }

    /// The flag argument `key`, `nil` when it is absent or null.
    static func flag(_ key: String, in arguments: [String: JSONValue]) throws(FlowToolArgumentError) -> Bool? {
        guard let value = arguments[key], !value.isNull else { return nil }
        switch value.boolValue.map({ $0 ? "true" : "false" }) ?? value.stringValue?.lowercased() {
        case "true": return true
        case "false": return false
        default: throw FlowToolArgumentError("`\(key)` must be true or false.")
        }
    }

    /// `text` on one line, as the page shows it.
    static func oneLine(_ text: String) -> String {
        Frontmatter.oneLine(text)
    }

    /// A required string argument.
    ///
    /// - Throws: `FlowToolArgumentError` when it is missing, empty or not a string.
    package static func required(_ key: String, in arguments: [String: JSONValue]) throws(FlowToolArgumentError)
        -> String
    {
        guard let value = trimmed(arguments[key]?.stringValue) else {
            throw FlowToolArgumentError("`\(key)` is required.")
        }
        return value
    }

    static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimming(.whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
