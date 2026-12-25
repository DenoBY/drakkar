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

/// The arguments of `flow_line_save`, checked for shape; the line itself is checked by
/// ``FlowFile`` when it is built.
package struct FlowLineArguments: Sendable, Hashable {
    /// The flow by id or name; `nil` for the caller's project flow.
    package var flow: String?
    /// The line to update; `nil` adds a line.
    package var id: String?
    /// Header values as the line's file spells them: `kind`, `title`, `enabled` and the kind's keys.
    package var fields: [String: String]
    /// The text below the header; `nil` keeps the line's.
    package var text: String?

    package init(flow: String? = nil, id: String? = nil, fields: [String: String] = [:], text: String? = nil) {
        self.flow = flow
        self.id = id
        self.fields = fields
        self.text = text
    }

    /// Reads the arguments of a `flow_line_save` call.
    ///
    /// - Parameter arguments: The call's `arguments` as the agent sent them.
    /// - Returns: The arguments, or what is wrong with them.
    package static func parse(_ arguments: [String: JSONValue]) -> Result<FlowLineArguments, FlowToolArgumentError> {
        let known = Set(["flow", "id", "kind", "title", "enabled", "text"] + FlowMCPTools.lineFieldKeys)
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(FlowToolArgumentError("`\(unknown)` is not a field of a flow line."))
        }
        var parsed = FlowLineArguments()
        do {
            try parsed.readStrings(arguments)
        } catch {
            return .failure(error)
        }
        if let value = arguments["enabled"], !value.isNull {
            guard let enabled = value.boolValue ?? Self.bool(value.stringValue) else {
                return .failure(FlowToolArgumentError("`enabled` must be true or false."))
            }
            parsed.fields["enabled"] = enabled ? "true" : "false"
        }
        if let value = arguments["time-limit"], !value.isNull {
            guard let seconds = value.intValue ?? value.stringValue.flatMap({ Int($0) }) else {
                return .failure(FlowToolArgumentError("`time-limit` must be whole seconds, 1 to 3600."))
            }
            parsed.fields["time-limit"] = String(seconds)
        }
        if parsed.fields["kind"] == "plugin" {
            return .failure(FlowToolArgumentError("Plugin lines come from Import in Settings › Flows, not from tools."))
        }
        return .success(parsed)
    }

    /// The line these arguments make, checked as a line file is.
    ///
    /// Updating `existing` keeps the fields not given; a new kind starts from its title, switch, set
    /// and About only (a "when the role finishes" line has no set of its own); a `set` of `""` takes
    /// the line out of its set, an `about` of `""` clears it.
    ///
    /// - Parameters:
    ///   - id: The line's id.
    ///   - existing: The line with that id now, `nil` for a new line.
    ///   - reserved: The words no name in the line may start with (``FlowSlug/isValid(_:reserved:)``).
    /// - Returns: The line.
    /// - Throws: `FlowToolArgumentError`: a new line without a kind or text, a line that starts
    ///   running a command or a check (new, a new kind or a new `action`) without `about`, or the
    ///   file's problem, such as `reviewer.md: unknown model "opuss"`.
    package func line(
        id: String,
        replacing existing: FlowLine?,
        reserved: [String]
    ) throws(FlowToolArgumentError) -> FlowLine {
        var (header, body) = try start(from: existing)
        // A finish check that stops handing work to a role drops the role, as the file allows no role then.
        if let action = fields["action"], action != "hand-to", fields["role"] == nil {
            header.removeAll { $0.0 == "role" }
        }
        for key in ["kind", "title", "enabled"] + FlowMCPTools.lineFieldKeys {
            guard let value = fields[key] else { continue }
            if key == "set" || key == "about", value.isEmpty {
                header.removeAll { $0.0 == key }
                continue
            }
            if let index = header.firstIndex(where: { $0.0 == key }) {
                header[index].1 = value
            } else {
                header.append((key, value))
            }
        }
        if let text { body = text }
        let line: FlowLine
        do {
            line = try FlowFile.parseLine(FlowFile.text(header: header, body: body), id: id, reserved: reserved)
        } catch {
            throw FlowToolArgumentError(ErrorText.of(error))
        }
        if let retired = line.retiredSetting, retired != existing?.retiredSetting {
            throw FlowToolArgumentError(FlowToolAnswers.reason(for: retired))
        }
        try Self.requireAbout(of: line, replacing: existing)
        return Self.keepingFiles(of: existing, in: line)
    }

    /// The kinds of lines that run a command or a check.
    private static let kindsNeedingAbout: Set = [
        "role-done", "message-command", "tool-check", "finish-check", "raw-hook",
    ]

    /// Checks that a line which starts running a command or a check says what it does.
    ///
    /// The user reads its About, not its command, in the list. A line kept as it was may stay
    /// without one.
    private static func requireAbout(of line: FlowLine, replacing existing: FlowLine?) throws(FlowToolArgumentError) {
        let kind = FlowFile.kindName(of: line.kind)
        guard kindsNeedingAbout.contains(kind), line.about.trimming(.whitespaces).isEmpty else { return }
        if let existing, FlowFile.kindName(of: existing.kind) == kind, action(of: existing) == action(of: line) {
            return
        }
        throw FlowToolArgumentError(
            "`about` is required for a line that runs a command or a check: one line on what it does."
        )
    }

    /// The `action` header value of `line`, `nil` for a kind without one.
    private static func action(of line: FlowLine) -> String? {
        FlowFile.fields(of: line).header.first { $0.0 == "action" }?.1
    }

    /// The header and text an update of `existing` starts from; a new line starts empty.
    private func start(from existing: FlowLine?) throws(FlowToolArgumentError) -> ([(String, String)], String) {
        guard let existing else {
            guard fields["kind"] != nil else {
                throw FlowToolArgumentError("`kind` is required for a new line.")
            }
            guard let text, !text.trimming(.whitespacesAndNewlines).isEmpty else {
                throw FlowToolArgumentError("`text` is required for a new line.")
            }
            return ([], "")
        }
        let (pairs, text) = FlowFile.fields(of: existing)
        guard let kind = fields["kind"], kind != pairs.first?.1 else { return (pairs, text) }
        // A "when the role finishes" line is in its role's set, so it has no set of its own.
        let kept = kind == "role-done" ? ["title", "enabled", "about"] : ["title", "enabled", "set", "about"]
        return (pairs.filter { kept.contains($0.0) }, "")
    }

    /// `line` with the folder files of the skill `existing`: only SKILL.md changes, the files next to
    /// it stay as they are on disk.
    private static func keepingFiles(of existing: FlowLine?, in line: FlowLine) -> FlowLine {
        guard case .skill(var skill) = line.kind, case .skill(let old) = existing?.kind else { return line }
        skill.files = old.files
        skill.isFolder = old.isFolder
        var kept = line
        kept.kind = .skill(skill)
        return kept
    }

    /// Reads every argument that is a string: `flow`, `id`, `text` and the header values.
    private mutating func readStrings(_ arguments: [String: JSONValue]) throws(FlowToolArgumentError) {
        for key in ["flow", "id", "kind", "title", "text"] + FlowMCPTools.lineFieldKeys where key != "time-limit" {
            guard let value = arguments[key], !value.isNull else { continue }
            guard let string = value.stringValue else { throw FlowToolArgumentError("`\(key)` must be a string.") }
            switch key {
            case "flow": flow = FlowToolArguments.trimmed(string)
            case "id": id = FlowToolArguments.trimmed(string)
            case "text": text = string
            default: fields[key] = string
            }
        }
    }

    static func bool(_ text: String?) -> Bool? {
        switch text?.lowercased() {
        case "true": true
        case "false": false
        default: nil
        }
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

/// The arguments of `flow_set_save`.
package struct FlowSetArguments: Sendable, Hashable {
    /// The flow by id or name; `nil` for the caller's project flow.
    package var flow: String?
    /// The set to change; `nil` creates one.
    package var set: String?
    package var name: String?
    package var about: String?
    package var enabled: Bool?

    package init(
        flow: String? = nil,
        set: String? = nil,
        name: String? = nil,
        about: String? = nil,
        enabled: Bool? = nil
    ) {
        self.flow = flow
        self.set = set
        self.name = name
        self.about = about
        self.enabled = enabled
    }

    /// Reads the arguments of a `flow_set_save` call.
    package static func parse(_ arguments: [String: JSONValue]) -> Result<FlowSetArguments, FlowToolArgumentError> {
        let known: Set = ["flow", "set", "name", "about", "enabled"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(FlowToolArgumentError("`\(unknown)` is not a field of a set."))
        }
        var parsed = FlowSetArguments()
        do {
            parsed.flow = try string("flow", in: arguments).flatMap(FlowToolArguments.trimmed)
            parsed.set = try string("set", in: arguments).flatMap(FlowToolArguments.trimmed)
            parsed.name = try string("name", in: arguments).flatMap(FlowToolArguments.trimmed)
            parsed.about = try string("about", in: arguments)?.trimming(.whitespacesAndNewlines)
        } catch {
            return .failure(error)
        }
        if let value = arguments["enabled"], !value.isNull {
            guard let enabled = value.boolValue ?? FlowLineArguments.bool(value.stringValue) else {
                return .failure(FlowToolArgumentError("`enabled` must be true or false."))
            }
            parsed.enabled = enabled
        }
        if parsed.set == nil, parsed.name == nil {
            return .failure(FlowToolArgumentError("`name` is required for a new set; give `set` to change one."))
        }
        return .success(parsed)
    }
}

extension FlowSetArguments {
    /// The string argument `key`, `nil` when it is absent or null.
    private static func string(_ key: String, in arguments: [String: JSONValue]) throws(FlowToolArgumentError)
        -> String?
    {
        guard let value = arguments[key], !value.isNull else { return nil }
        guard let string = value.stringValue else { throw FlowToolArgumentError("`\(key)` must be a string.") }
        return string
    }
}

/// Reading the small arguments of the flow tools.
package enum FlowToolArguments {
    /// The `flow` argument; `nil` when it is absent or empty.
    ///
    /// - Throws: `FlowToolArgumentError` when it is not a string.
    package static func flow(_ arguments: [String: JSONValue]) throws(FlowToolArgumentError) -> String? {
        guard let value = arguments["flow"], !value.isNull else { return nil }
        guard let string = value.stringValue else { throw FlowToolArgumentError("`flow` must be a string.") }
        return trimmed(string)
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
