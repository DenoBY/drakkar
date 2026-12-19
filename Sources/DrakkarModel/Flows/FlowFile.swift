#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads and writes the files of a flow folder.
///
/// A flow is a folder `flows/<flow-slug>/` with a `flow.json` and one `<line-id>.md` per line. A
/// skill is a folder instead: `<line-id>/SKILL.md` is its line file, and any other
/// files and folders in it (scripts, templates, references) go into the plugin next to it as they
/// are. A skill written as one `<line-id>.md` file before skills were folders is still read.
/// People edit these files by hand, so the format is small and strict. A line file with a key or a
/// value this Drakkar does not know, such as one a newer Drakkar wrote, is reported and not read:
/// this Drakkar writes it only when the user saves that line again.
///
/// Each set has its own folder, named by the set's id, with the files and skill folders of its
/// lines; lines in no set are at the root of the flow's folder:
///
///     flows/default/flow.json
///     flows/default/keep-context-clean.md      a line in no set
///     flows/default/planning/plan-gate.md      a line of the set planning
///     flows/default/planning/plan/SKILL.md     a skill of the set planning
///
/// The `set` key of a line decides its set, not the folder it is in; Drakkar moves a line into the
/// folder of its set when it writes it, and lines of a set kept at the root, as written before
/// sets had folders, are read too. Line ids are unique in the whole flow. A folder that is neither
/// a skill folder nor named by a set in `flow.json` is reported and not read.
///
/// `flow.json` holds the flow's name, the order of its lines and its sets, if it has any:
///
///     {"lines": ["reviewer", "run-tests"], "name": "Default",
///      "sets": [{"about": "Review before finishing", "enabled": true, "id": "review", "name": "Review"}]}
///
/// A set needs `id` (kebab-case; lines name the set by it, so renaming the set keeps it) and `name`;
/// `about` defaults to empty and `enabled` (`true` or `false`) to `true`. A set without them, with a
/// bad id or with an id listed before is left out and reported; the other sets are read.
///
/// A line file is a header between two `---` lines, then the line's long text:
///
///     ---
///     kind: role
///     title: Reviewer
///     enabled: true
///     call-it-for: Reviewing the diff before finishing
///     model: sonnet
///     access: read-only
///     ---
///
///     Read the diff and list real problems only.
///
/// Header lines are `key: value`, one per line; blank lines are skipped. A value is the rest of the
/// line with surrounding spaces removed; wrap it in `"…"` to keep surrounding spaces (Drakkar writes
/// an empty value as `""`). There are no
/// comments, lists, escapes or multi-line values. An unknown key, a repeated key or a value outside
/// a key's list is an error. Every kind takes `title` (default: the file name) and `enabled` (`true`
/// or `false`, default `true`). Every kind but `plugin` and `role-done` takes `set`, the id of a set
/// in `flow.json`; the line then works only while that set is on, and a line naming a set
/// `flow.json` does not have does nothing. A `role-done` line is in its role's set and works only
/// while its role does. Every kind takes `about`, one line on what the line does, shown under its
/// name (default: empty). `time-limit` is whole seconds, 1 to 3600, default 120. A command is a
/// script of `/bin/sh`; one that starts with `#!` is a program the system runs by that line, such
/// as `#!/usr/bin/python3 -I`. Whether a command may run is not in these files: Drakkar keeps approvals on this Mac (see
/// ``FlowLine/approvalText(inFlow:loading:)``), so editing a file cannot approve it. Kinds, their keys and
/// what the text below the header is:
///
/// - `rule` — the rule text.
/// - `rule-when-fits` — `when` (required); the rule text.
/// - `skill` — `name` (kebab-case, default: the folder name), `when` (required); the body the agent
///   reads. A skill whose body runs a command as the agent loads it or whose folder holds an
///   executable file waits for Allow, keyed by every file of the folder.
/// - `role` — `call-it-for` (required), `model` (`same-as-main`, `opus`, `sonnet`, `haiku`; default
///   `same-as-main`), `access` (`read-only`, `can-edit`; default `read-only`); the instructions.
/// - `role-done` — `role` (the role's file name, required), `time-limit`; the command.
/// - `message-command` — `time-limit`; the command.
/// - `tool-check` — `timing` (`before`, `after`, `after-failure`), `tools` (the agent's tool names,
///   `Tool: pattern` for a command, empty for all), `action` (`command`, `reminder`), all required;
///   `time-limit`; `block`; the command or the reminder.
/// - `finish-check` — `condition` (`always`, `files-changed`; default `always`), `action`
///   (`command`, `reminder`, `hand-to`; required), `role` (only with `hand-to`, required there),
///   `time-limit`; `block`; the command, the reminder, or what to ask the role.
/// - `raw-hook` — `event` (required), `matcher` (default empty); the hook handler as a JSON object.
/// - `plugin` — `plugin` (the imported plugin's folder name, required); no text.
///
/// `block` (`always`, `once`; default `always`) says how often a failing command stops the agent:
/// `once` lets a failure through when this line showed the agent every line of its output before,
/// in the same session (``FlowBlocking``). A reminder or a hand-to keeps it and does not use it.
package enum FlowFile {
    /// The name of a flow's manifest file.
    package static let manifestName = "flow.json"
    /// The extension of line files.
    package static let lineExtension = "md"
    /// The line file inside a skill's folder.
    package static let skillFileName = "SKILL.md"

    // MARK: - Line files

    /// Reads a line file.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - id: The file name without `.md`.
    ///   - reserved: The words no name in it may start with (``FlowSlug/isValid(_:reserved:)``).
    /// - Returns: The line, with `id` as its id.
    /// - Throws: `FlowFileError` naming the file and the problem.
    package static func parseLine(_ data: Data, id: String, reserved: [String]) throws(FlowFileError) -> FlowLine {
        guard let text = String(data: data, encoding: .utf8) else {
            throw FlowFileError(file: fileName(of: id), problem: .notText)
        }
        return try parseLine(text, id: id, reserved: reserved)
    }

    /// Reads the text of a line file.
    ///
    /// - Parameters:
    ///   - text: The file's text.
    ///   - id: The file name without `.md`.
    ///   - reserved: The words no name in it may start with (``FlowSlug/isValid(_:reserved:)``).
    /// - Returns: The line, with `id` as its id.
    /// - Throws: `FlowFileError` naming the file and the problem.
    package static func parseLine(_ text: String, id: String, reserved: [String]) throws(FlowFileError) -> FlowLine {
        let file = fileName(of: id)
        let (pairs, body) = try split(text, file: file)
        var header = try Header(file: file, pairs: pairs, reserved: reserved)
        let kindName = try header.required("kind")
        let title = header.optional("title") ?? id
        let enabled = try header.bool("enabled", default: true)
        let set = try header.optionalName("set")
        let about = header.optional("about") ?? ""
        let kind = try parseKind(kindName, id: id, header: &header, body: body)
        try header.checkAllUsed(kind: kindName)
        if set != nil, kindName == KindName.plugin || kindName == KindName.roleDone {
            throw FlowFileError(file: file, problem: .setNotAllowed(kind: kindName))
        }
        return FlowLine(id: id, title: title, enabled: enabled, set: set, about: about, kind: kind)
    }

    /// The text of a line file for `line`; reading it back gives `line`.
    package static func serialize(_ line: FlowLine) -> String {
        let (pairs, body) = fields(of: line)
        return text(header: pairs, body: body)
    }

    /// Returns the header pairs and the text of the file of `line`.
    ///
    /// Pairs are in file order: `kind`, `title`, `enabled`, `set` and `about` when the line has them,
    /// then the kind's keys.
    package static func fields(of line: FlowLine) -> (header: [(String, String)], text: String) {
        var pairs: [(String, String)] = [("kind", kindName(of: line.kind)), ("title", line.title)]
        pairs.append(("enabled", line.enabled ? "true" : "false"))
        if let set = line.set {
            pairs.append(("set", set))
        }
        if !line.about.isEmpty {
            pairs.append(("about", line.about))
        }
        let (fields, body) = fieldsAndBody(of: line.kind)
        return (pairs + fields, body)
    }

    /// The text of a line file with `header` pairs and `body` below them; ``parseLine(_:id:)`` reads
    /// it back, checking every key and value.
    package static func text(header: [(String, String)], body: String) -> String {
        var text = "---\n"
        for (key, value) in header {
            text += "\(key): \(headerValue(value))\n"
        }
        text += "---\n"
        let trimmed = body.trimming(.newlines)
        if !trimmed.isEmpty {
            text += "\n\(trimmed)\n"
        }
        return text
    }

    /// The name of the file of line `id`.
    package static func fileName(of id: String) -> String {
        "\(id).\(lineExtension)"
    }

    // MARK: - Manifest

    /// Reads `flow.json`.
    ///
    /// Keys other than `name`, `lines` and `sets` are kept as they are for writing the manifest back, so a key a
    /// newer Drakkar wrote is not lost; a missing `lines` is an empty order, a missing `sets` no sets.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - reserved: The words no set id may start with (``FlowSlug/isValid(_:reserved:)``).
    /// - Returns: The manifest.
    /// - Throws: `FlowFileError` when the file is not a JSON object with a string `name`.
    package static func parseManifest(_ data: Data, reserved: [String]) throws(FlowFileError) -> FlowManifest {
        var skipped: [FlowFileError] = []
        return try parseManifest(data, skipped: &skipped, reserved: reserved)
    }

    /// Reads `flow.json`, leaving out the sets that cannot be read.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - skipped: Gets one error per set left out: without `id` or `name`, with a bad id, or with an
    ///     id listed before (the first one is kept).
    ///   - reserved: The words no set id may start with (``FlowSlug/isValid(_:reserved:)``).
    /// - Returns: The manifest with the sets that read.
    /// - Throws: `FlowFileError` when the file is not a JSON object with a string `name`, or its
    ///   `lines` or `sets` is not a list.
    package static func parseManifest(
        _ data: Data,
        skipped: inout [FlowFileError],
        reserved: [String]
    ) throws(FlowFileError) -> FlowManifest {
        let fields = try manifestFields(data)
        guard case .string(let name)? = fields["name"] else { throw manifestError("missing \"name\"") }
        var ids: [String] = []
        if let lines = fields["lines"] {
            guard let list = lines.arrayValue, list.allSatisfy({ $0.stringValue != nil }) else {
                throw manifestError("\"lines\" is not a list of line names")
            }
            ids = list.compactMap(\.stringValue)
        }
        var sets: [FlowSet] = []
        if let records = fields["sets"] {
            guard case .array(let list) = records else { throw manifestError("\"sets\" is not a list of sets") }
            for (index, record) in list.enumerated() {
                do throws(FlowFileError) {
                    let set = try parseSet(record, number: index + 1, reserved: reserved)
                    guard !sets.contains(where: { $0.id == set.id }) else {
                        throw setError("set \"\(set.id)\" is listed twice; the first one is used")
                    }
                    sets.append(set)
                } catch {
                    skipped.append(error)
                }
            }
        }
        var manifest = FlowManifest(name: name, lines: ids, sets: sets)
        manifest.otherFields = fields.filter { !manifestKeys.contains($0.key) }
        return manifest
    }

    private static let manifestKeys: Set<String> = ["name", "lines", "sets"]

    /// The members of the object `flow.json` holds.
    private static func manifestFields(_ data: Data) throws(FlowFileError) -> [String: JSONValue] {
        switch try? JSONDecoder().decode(JSONValue.self, from: data) {
        case .object(let fields): fields
        case .array: throw manifestError("not a JSON object")
        // A file of one bare value, such as `5`, is not a JSON document here.
        default: throw manifestError("not valid JSON")
        }
    }

    /// The contents of `flow.json` for `manifest`, with the keys it kept from the file it was read from; `sets` only
    /// when it has any, so a flow without sets keeps the file it had.
    package static func serialize(_ manifest: FlowManifest) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var fields = manifest.otherFields
        fields["name"] = .string(manifest.name)
        fields["lines"] = .array(manifest.lines.map(JSONValue.string))
        if !manifest.sets.isEmpty {
            fields["sets"] = .array(
                manifest.sets.map { set in
                    [
                        "id": .string(set.id), "name": .string(set.name), "about": .string(set.about),
                        "enabled": .bool(set.enabled),
                    ]
                }
            )
        }
        // Plain values: encoding cannot fail.
        let data = (try? encoder.encode(JSONValue.object(fields))) ?? Data()
        return data + Data("\n".utf8)
    }

    /// One entry of `sets`; `number` counts from 1 and names an entry without an id.
    private static func parseSet(
        _ record: JSONValue,
        number: Int,
        reserved: [String]
    ) throws(FlowFileError) -> FlowSet {
        guard case .object(let fields) = record else { throw setError("set \(number) is not a JSON object") }
        guard case .string(let id)? = fields["id"] else { throw setError("set \(number) has no \"id\"") }
        guard FlowSlug.isValid(id, reserved: reserved) else {
            throw setError("set id \"\(id)\" is not kebab-case, like my-set")
        }
        guard case .string(let name)? = fields["name"], !name.trimming(.whitespacesAndNewlines).isEmpty
        else { throw setError("set \"\(id)\" has no \"name\"") }
        var about = ""
        if let value = fields["about"] {
            guard case .string(let text) = value else { throw setError("set \"\(id)\": \"about\" is not text") }
            about = text
        }
        var enabled = true
        if let value = fields["enabled"] {
            guard case .bool(let flag) = value else {
                throw setError("set \"\(id)\": \"enabled\" must be true or false")
            }
            enabled = flag
        }
        return FlowSet(id: id, name: name, about: about, enabled: enabled)
    }

    private static func setError(_ reason: String) -> FlowFileError {
        FlowFileError(file: manifestName, problem: .invalidSet(reason))
    }

    private static func manifestError(_ reason: String) -> FlowFileError {
        FlowFileError(file: manifestName, problem: .invalidManifest(reason))
    }

    // MARK: - Kinds

    private enum KindName {
        static let rule = "rule"
        static let ruleWhenFits = "rule-when-fits"
        static let skill = "skill"
        static let role = "role"
        static let roleDone = "role-done"
        static let messageCommand = "message-command"
        static let toolCheck = "tool-check"
        static let finishCheck = "finish-check"
        static let rawHook = "raw-hook"
        static let plugin = "plugin"
    }

    /// The `kind` value of a line file.
    package static func kindName(of kind: FlowLine.Kind) -> String {
        switch kind {
        case .rule: KindName.rule
        case .ruleWhenFits: KindName.ruleWhenFits
        case .skill: KindName.skill
        case .role: KindName.role
        case .roleDone: KindName.roleDone
        case .messageCommand: KindName.messageCommand
        case .toolCheck: KindName.toolCheck
        case .finishCheck: KindName.finishCheck
        case .rawHook: KindName.rawHook
        case .plugin: KindName.plugin
        }
    }

    // One flat case per kind keeps the format readable next to the doc above.
    // swiftlint:disable:next cyclomatic_complexity
    private static func parseKind(
        _ name: String,
        id: String,
        header: inout Header,
        body: String
    ) throws(FlowFileError) -> FlowLine.Kind {
        switch name {
        case KindName.rule:
            return .rule(text: body)
        case KindName.ruleWhenFits:
            return .ruleWhenFits(when: try header.required("when"), text: body)
        case KindName.skill:
            let skillName = try header.name("name", default: id)
            return .skill(FlowSkill(name: skillName, when: try header.required("when"), body: body))
        case KindName.role:
            let callItFor = try header.required("call-it-for")
            let model = try header.choice("model", default: FlowRole.Model.sameAsMain)
            let access = try header.choice("access", default: FlowRole.Access.readOnly)
            return .role(FlowRole(callItFor: callItFor, instructions: body, model: model, access: access))
        case KindName.roleDone:
            let role = try header.name("role", default: nil)
            return .roleDone(FlowRoleDone(role: role, command: body, timeLimit: try header.timeLimit()))
        case KindName.messageCommand:
            return .messageCommand(FlowCommand(command: body, timeLimit: try header.timeLimit()))
        case KindName.toolCheck:
            return .toolCheck(try parseToolCheck(header: &header, body: body))
        case KindName.finishCheck:
            return .finishCheck(try parseFinishCheck(header: &header, body: body))
        case KindName.rawHook:
            let event = try header.required("event")
            let matcher = header.optional("matcher") ?? ""
            guard case .object? = try? JSONDecoder().decode(JSONValue.self, from: Data(body.utf8)) else {
                throw FlowFileError(file: header.file, problem: .invalidHookJSON)
            }
            return .rawHook(FlowRawHook(event: event, matcher: matcher, handler: body))
        case KindName.plugin:
            let plugin = try header.required("plugin")
            guard body.isEmpty else { throw FlowFileError(file: header.file, problem: .unexpectedBody(kind: name)) }
            return .plugin(name: plugin)
        default:
            throw FlowFileError(file: header.file, problem: .unknownValue(key: "kind", value: name))
        }
    }

    private enum ToolActionName: String {
        case command, reminder
    }

    private enum CheckActionName: String {
        case command, reminder
        case handTo = "hand-to"
    }

    private static func parseToolCheck(header: inout Header, body: String) throws(FlowFileError) -> FlowToolCheck {
        let timing = try header.requiredChoice("timing", as: FlowToolCheck.Timing.self)
        let tools = try header.required("tools")
        let action: FlowCheckAction =
            switch try header.requiredChoice("action", as: ToolActionName.self) {
            case .command: .command(body)
            case .reminder: .reminder(body)
            }
        return FlowToolCheck(
            timing: timing,
            tools: tools,
            action: action,
            timeLimit: try header.timeLimit(),
            blocking: try header.choice("block", default: FlowBlocking.always)
        )
    }

    private static func parseFinishCheck(header: inout Header, body: String) throws(FlowFileError) -> FlowFinishCheck {
        let condition = try header.choice("condition", default: FlowFinishCheck.Condition.always)
        let actionName = try header.requiredChoice("action", as: CheckActionName.self)
        let action: FlowFinishCheck.Action
        switch actionName {
        case .command: action = .command(body)
        case .reminder: action = .reminder(body)
        case .handTo: action = .handTo(role: try header.name("role", default: nil), message: body)
        }
        if actionName != .handTo, header.optional("role") != nil {
            throw FlowFileError(file: header.file, problem: .roleWithoutHandTo)
        }
        return FlowFinishCheck(
            condition: condition,
            action: action,
            timeLimit: try header.timeLimit(),
            blocking: try header.choice("block", default: FlowBlocking.always)
        )
    }

    /// The kind's header fields in file order, and its text below the header.
    private static func fieldsAndBody(of kind: FlowLine.Kind) -> ([(String, String)], String) {
        switch kind {
        case .rule(let text):
            return ([], text)
        case .ruleWhenFits(let when, let text):
            return ([("when", when)], text)
        case .skill(let skill):
            return ([("name", skill.name), ("when", skill.when)], skill.body)
        case .role(let role):
            let fields = [
                ("call-it-for", role.callItFor), ("model", role.model.rawValue), ("access", role.access.rawValue),
            ]
            return (fields, role.instructions)
        case .roleDone(let done):
            return ([("role", done.role), timeLimitField(done.timeLimit)], done.command)
        case .messageCommand(let command):
            return ([timeLimitField(command.timeLimit)], command.command)
        case .toolCheck(let check):
            return fieldsAndBody(of: check)
        case .finishCheck(let check):
            return fieldsAndBody(of: check)
        case .rawHook(let hook):
            return ([("event", hook.event), ("matcher", hook.matcher)], hook.handler)
        case .plugin(let name):
            return ([("plugin", name)], "")
        }
    }

    private static func fieldsAndBody(of check: FlowToolCheck) -> ([(String, String)], String) {
        let (action, text) =
            switch check.action {
            case .command(let command): (ToolActionName.command, command)
            case .reminder(let reminder): (ToolActionName.reminder, reminder)
            }
        let fields = [
            ("timing", check.timing.rawValue), ("tools", check.tools), ("action", action.rawValue),
            timeLimitField(check.timeLimit),
        ]
        return (fields + blockingFields(check.blocking), text)
    }

    private static func fieldsAndBody(of check: FlowFinishCheck) -> ([(String, String)], String) {
        var fields = [("condition", check.condition.rawValue)]
        let text: String
        switch check.action {
        case .command(let command):
            fields.append(("action", CheckActionName.command.rawValue))
            text = command
        case .reminder(let reminder):
            fields.append(("action", CheckActionName.reminder.rawValue))
            text = reminder
        case .handTo(let role, let message):
            fields += [("action", CheckActionName.handTo.rawValue), ("role", role)]
            text = message
        }
        fields.append(timeLimitField(check.timeLimit))
        return (fields + blockingFields(check.blocking), text)
    }

    private static func timeLimitField(_ limit: Duration) -> (String, String) {
        ("time-limit", String(limit.components.seconds))
    }

    /// `block` only when it is not the default: a file without it stays as an older Drakkar wrote it, and reads there.
    private static func blockingFields(_ blocking: FlowBlocking) -> [(String, String)] {
        blocking == .always ? [] : [("block", blocking.rawValue)]
    }

    // MARK: - Header syntax

    /// Splits a line file into header pairs and the trimmed text below the header.
    private static func split(_ text: String, file: String) throws(FlowFileError) -> ([(String, String)], String) {
        var normalized = text.replacing("\r\n", with: "\n")
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.trimming(.whitespaces) == "---" else {
            throw FlowFileError(file: file, problem: .noHeader)
        }
        guard
            let close = lines.indices.dropFirst().first(where: {
                lines[$0].trimming(.whitespaces) == "---"
            })
        else {
            throw FlowFileError(file: file, problem: .unclosedHeader)
        }
        var pairs: [(String, String)] = []
        for index in 1..<close {
            let line = lines[index]
            guard !line.trimming(.whitespaces).isEmpty else { continue }
            guard let colon = line.firstIndex(of: ":") else {
                throw FlowFileError(file: file, problem: .malformedLine(number: index + 1, text: String(line)))
            }
            let key = line[..<colon].trimming(.whitespaces)
            guard isKey(key) else {
                throw FlowFileError(file: file, problem: .malformedLine(number: index + 1, text: String(line)))
            }
            pairs.append((key, unquoted(line[line.index(after: colon)...].trimming(.whitespaces))))
        }
        let body = lines[(close + 1)...].joined(separator: "\n").trimming(.newlines)
        return (pairs, body)
    }

    private static func isKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return key.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        return String(value.dropFirst().dropLast())
    }

    /// `value` as one header line, quoted when reading it back would otherwise change it.
    private static func headerValue(_ value: String) -> String {
        let single = value.replacing("\r\n", with: " ").replacing("\n", with: " ")
        let needsQuotes =
            single.isEmpty || single != single.trimming(.whitespaces)
            || (single.count >= 2 && single.hasPrefix("\"") && single.hasSuffix("\""))
        return needsQuotes ? "\"\(single)\"" : single
    }

    /// Header values of one file, tracking which keys the kind used.
    private struct Header {
        let file: String
        /// The words no name in the file may start with.
        let reserved: [String]
        private var values: [String: String] = [:]
        private var order: [String] = []
        private var used: Set<String> = []

        init(file: String, pairs: [(String, String)], reserved: [String]) throws(FlowFileError) {
            self.file = file
            self.reserved = reserved
            for (key, value) in pairs {
                guard values[key] == nil else { throw FlowFileError(file: file, problem: .duplicateKey(key)) }
                values[key] = value
                order.append(key)
            }
        }

        mutating func optional(_ key: String) -> String? {
            used.insert(key)
            return values[key]
        }

        mutating func required(_ key: String) throws(FlowFileError) -> String {
            guard let value = optional(key) else { throw FlowFileError(file: file, problem: .missingKey(key)) }
            return value
        }

        mutating func bool(_ key: String, default fallback: Bool) throws(FlowFileError) -> Bool {
            switch optional(key) {
            case nil: return fallback
            case "true": return true
            case "false": return false
            case let value?: throw FlowFileError(file: file, problem: .notBoolean(key: key, value: value))
            }
        }

        mutating func choice<Value: RawRepresentable<String>>(
            _ key: String,
            default fallback: Value
        ) throws(FlowFileError) -> Value {
            guard let raw = optional(key) else { return fallback }
            guard let value = Value(rawValue: raw) else {
                throw FlowFileError(file: file, problem: .unknownValue(key: key, value: raw))
            }
            return value
        }

        /// A value from a fixed list that the file must set.
        mutating func requiredChoice<Value: RawRepresentable<String>>(
            _ key: String,
            as _: Value.Type
        ) throws(FlowFileError) -> Value {
            let raw = try required(key)
            guard let value = Value(rawValue: raw) else {
                throw FlowFileError(file: file, problem: .unknownValue(key: key, value: raw))
            }
            return value
        }

        /// A kebab-case name; `nil` default makes the key required.
        mutating func name(_ key: String, default fallback: String?) throws(FlowFileError) -> String {
            let value: String
            if let fallback {
                value = optional(key) ?? fallback
            } else {
                value = try required(key)
            }
            guard FlowSlug.isValid(value, reserved: reserved) else {
                throw FlowFileError(file: file, problem: .invalidName(key: key, value: value))
            }
            return value
        }

        /// A kebab-case name the file may leave out.
        mutating func optionalName(_ key: String) throws(FlowFileError) -> String? {
            guard let value = optional(key) else { return nil }
            guard FlowSlug.isValid(value, reserved: reserved) else {
                throw FlowFileError(file: file, problem: .invalidName(key: key, value: value))
            }
            return value
        }

        mutating func timeLimit() throws(FlowFileError) -> Duration {
            guard let raw = optional("time-limit") else { return FlowLine.defaultTimeLimit }
            guard let seconds = Int64(raw), seconds >= 1, seconds <= FlowLine.maxTimeLimit.components.seconds else {
                throw FlowFileError(file: file, problem: .invalidTimeLimit(raw))
            }
            return .seconds(seconds)
        }

        func checkAllUsed(kind: String) throws(FlowFileError) {
            if let unknown = order.first(where: { !used.contains($0) }) {
                throw FlowFileError(file: file, problem: .unknownKey(key: unknown, kind: kind))
            }
        }
    }
}
