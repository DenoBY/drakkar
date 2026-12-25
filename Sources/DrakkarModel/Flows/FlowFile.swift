#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads and writes `flow.json`, and checks the files next to it.
///
/// A flow is a folder `flows/<flow-slug>/` of the agents' own files, which goes to another Mac or to a colleague as it
/// is. What agents share is at its root; what only one agent reads is in that agent's folder, in the format of its own
/// documentation:
///
///     flows/default/flow.json
///     flows/default/rules/tone.md                    text every session gets, without a header
///     flows/default/skills/commit/SKILL.md           a skill, with its scripts and references next to it
///     flows/default/claude/hooks/gate/hook.json      hooks, with the scripts they run next to it
///     flows/default/claude/agents/reviewer.md        a subagent
///     flows/default/claude/skills/plan/SKILL.md      a skill only this agent reads
///     flows/default/claude/rules/plan-mode.md        a rule only this agent gets
///
/// ``FlowPlace`` lists the places. Names are kebab-case. Drakkar does not know the agents' keys: a file with one it never
/// saw reads and reaches the agent as it is. A folder at the root it does not know, such as that of an agent a newer
/// Drakkar runs, is reported, never read and never removed.
///
/// `hook.json` holds an object `hooks` as the agent's own settings do, with as many events and matchers as it needs. The
/// folder is `hooks/<name>/` in the plugin the agent loads, which is how a command names its script:
///
///     {"hooks": {"PreToolUse": [{"matcher": "Edit|Write", "hooks": [
///       {"type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}/hooks/gate/check.py\""}]}]}}
///
/// `flow.json` holds what no agent's file has a place for: the flow's name, the order of its lines with what each is
/// called and whether it is on, and its groups.
///
///     {"version": 2, "name": "Default",
///      "groups": [{"about": "Before finishing", "enabled": true, "id": "review", "name": "Review"}],
///      "items": [{"path": "rules/tone.md"},
///                {"about": "Asks for tests", "enabled": false, "group": "review", "name": "Test gate",
///                 "path": "claude/hooks/gate"}]}
///
/// An item needs `path`; without `name` the line goes by its file, without `enabled` it is on, without `group` it is in
/// none. A line without an item is on, last in the order. `lost` is a ``FlowLoss`` of a line that came over from the
/// format before, `left` the files of its folder that stayed in the history then. A group needs `id`, by which items name it, and `name`. An entry that does not read is reported
/// and left out, and its line is off. A key this Drakkar does not know is written back as it was.
///
/// Whether a line may run something is not in these files: Drakkar keeps approvals on this Mac (see
/// ``FlowLine/approvalText(inFlow:loading:)``), so editing a file cannot approve it.
package enum FlowFile {
    /// The name of a flow's manifest file.
    package static let manifestName = "flow.json"
    /// The version of the format, which `flow.json` states.
    package static let version = 2

    /// The hooks of the `hook.json` text `text` by event, and its other top-level keys.
    ///
    /// - Throws: `FlowFileError` when it is not JSON with an object `hooks`.
    package static func hooks(in text: String) throws(FlowFileError) -> (
        events: [String: JSONValue], other: [String: JSONValue]
    ) {
        guard case .object(var fields)? = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
            case .object(let events)? = fields.removeValue(forKey: "hooks")
        else { throw FlowFileError(file: FlowPlace.Kind.hook.mainFile ?? "", problem: .invalidHook) }
        return (events, fields)
    }

    // MARK: - Manifest

    /// Reads `flow.json`, leaving out the groups and items that cannot be read.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - skipped: Gets one error per entry left out: without what it needs, or listed before (the first one is kept).
    ///   - reserved: The words no group id may start with (``FlowSlug/isValid(_:reserved:)``).
    /// - Returns: The manifest with the entries that read.
    /// - Throws: `FlowFileError` when the file is not a JSON object with a string `name`, or its `items` or `groups` is
    ///   not a list.
    package static func parseManifest(
        _ data: Data,
        skipped: inout [FlowFileError],
        reserved: [String]
    ) throws(FlowFileError) -> FlowManifest {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw manifestError("not valid JSON")
        }
        guard case .object(var fields) = value else { throw manifestError("not a JSON object") }
        guard case .string(let name)? = fields.removeValue(forKey: "name") else {
            throw manifestError("missing \"name\"")
        }
        fields["version"] = nil
        var manifest = FlowManifest(name: name)
        let listed = fields["items"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
        manifest.items = try entries(of: "items", in: &fields, skipped: &skipped, id: \.path, item)
        for path in listed where !manifest.items.contains(where: { $0.path == path }) {
            var unread = FlowManifest.Item(path: path)
            unread.enabled = false
            manifest.items.append(unread)
        }
        let groups = try entries(of: "groups", in: &fields, skipped: &skipped, id: \.group.id, group)
        manifest.groups = groups.map(\.group)
        manifest.otherGroupFields = Dictionary(uniqueKeysWithValues: groups.map { ($0.group.id, $0.otherFields) })
        if let taken = manifest.groups.first(where: { !FlowSlug.isValid($0.id, reserved: reserved) }) {
            skipped.append(entryError("group id \"\(taken.id)\" is not kebab-case, like my-group"))
            manifest.groups.removeAll { !FlowSlug.isValid($0.id, reserved: reserved) }
        }
        manifest.otherFields = fields
        return manifest
    }

    /// The contents of `flow.json` for `manifest`, with the keys it kept from the file it was read from.
    package static func serialize(_ manifest: FlowManifest) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var fields = manifest.otherFields
        fields["version"] = .number(Double(version))
        fields["name"] = .string(manifest.name)
        fields["items"] = .array(manifest.items.map(record))
        if !manifest.groups.isEmpty {
            fields["groups"] = .array(
                manifest.groups.map { group in
                    var fields = manifest.otherGroupFields[group.id] ?? [:]
                    fields["id"] = .string(group.id)
                    fields["name"] = .string(group.name)
                    fields["about"] = .string(group.about)
                    fields["enabled"] = .bool(group.enabled)
                    return .object(fields)
                }
            )
        }
        // Plain values: encoding cannot fail.
        let data = (try? encoder.encode(JSONValue.object(fields))) ?? Data()
        return data + Data("\n".utf8)
    }

    /// The entries of the list `key`, taken out of `fields`.
    private static func entries<Entry>(
        of key: String,
        in fields: inout [String: JSONValue],
        skipped: inout [FlowFileError],
        id: (Entry) -> String,
        _ read: ([String: JSONValue], Int) throws(FlowFileError) -> Entry
    ) throws(FlowFileError) -> [Entry] {
        guard let value = fields.removeValue(forKey: key) else { return [] }
        guard case .array(let records) = value else { throw manifestError("\"\(key)\" is not a list") }
        var entries: [Entry] = []
        var seen: Set<String> = []
        for (index, record) in records.enumerated() {
            do throws(FlowFileError) {
                guard case .object(let record) = record else {
                    throw entryError("entry \(index + 1) of \"\(key)\" is not a JSON object")
                }
                let entry = try read(record, index + 1)
                guard seen.insert(id(entry)).inserted else {
                    throw entryError("\"\(id(entry))\" is listed twice in \"\(key)\"; the first one is used")
                }
                entries.append(entry)
            } catch {
                skipped.append(error)
            }
        }
        return entries
    }

    private static func item(_ record: [String: JSONValue], number: Int) throws(FlowFileError) -> FlowManifest.Item {
        var fields = record
        guard case .string(let path)? = fields.removeValue(forKey: "path") else {
            throw entryError("item \(number) has no \"path\"")
        }
        let context = "item \"\(path)\""
        var item = FlowManifest.Item(path: path)
        item.name = try text("name", of: context, in: &fields)
        item.about = try text("about", of: context, in: &fields) ?? ""
        item.enabled = try flag("enabled", of: context, in: &fields)
        item.group = try text("group", of: context, in: &fields)
        item.lost = try text("lost", of: context, in: &fields).flatMap(FlowLoss.init(rawValue:))
        item.leftBehind = fields.removeValue(forKey: "left")?.arrayValue?.compactMap(\.stringValue)
        item.otherFields = fields
        return item
    }

    private static func record(_ item: FlowManifest.Item) -> JSONValue {
        var fields = item.otherFields
        fields["path"] = .string(item.path)
        if let name = item.name { fields["name"] = .string(name) }
        if !item.about.isEmpty { fields["about"] = .string(item.about) }
        if !item.enabled { fields["enabled"] = false }
        if let group = item.group { fields["group"] = .string(group) }
        if let lost = item.lost { fields["lost"] = .string(lost.rawValue) }
        if let left = item.leftBehind { fields["left"] = .array(left.map(JSONValue.string)) }
        return .object(fields)
    }

    private static func group(_ record: [String: JSONValue], number: Int) throws(FlowFileError) -> (
        group: FlowGroup, otherFields: [String: JSONValue]
    ) {
        var fields = record
        guard case .string(let id)? = fields.removeValue(forKey: "id") else {
            throw entryError("group \(number) has no \"id\"")
        }
        let context = "group \"\(id)\""
        guard let name = try text("name", of: context, in: &fields), !name.trimming(.whitespacesAndNewlines).isEmpty
        else { throw entryError("\(context) has no \"name\"") }
        let group = FlowGroup(
            id: id,
            name: name,
            about: try text("about", of: context, in: &fields) ?? "",
            enabled: try flag("enabled", of: context, in: &fields)
        )
        return (group, fields)
    }

    private static func text(_ key: String, of context: String, in fields: inout [String: JSONValue])
        throws(FlowFileError) -> String?
    {
        guard let value = fields.removeValue(forKey: key) else { return nil }
        guard case .string(let text) = value else { throw entryError("\(context): \"\(key)\" is not text") }
        return text
    }

    private static func flag(_ key: String, of context: String, in fields: inout [String: JSONValue])
        throws(FlowFileError) -> Bool
    {
        guard let value = fields.removeValue(forKey: key) else { return true }
        guard case .bool(let flag) = value else { throw entryError("\(context): \"\(key)\" must be true or false") }
        return flag
    }

    private static func entryError(_ reason: String) -> FlowFileError {
        FlowFileError(file: manifestName, problem: .invalidEntry(reason))
    }

    private static func manifestError(_ reason: String) -> FlowFileError {
        FlowFileError(file: manifestName, problem: .invalidManifest(reason))
    }
}

/// The contents of a flow's `flow.json`: its name, its lines in order with what the page says of each, its groups.
package struct FlowManifest: Sendable, Hashable {
    /// What `flow.json` says of one line.
    package struct Item: Sendable, Hashable {
        /// The line, by ``FlowPlace/path``.
        package var path: String
        /// `nil` for a line that goes by its file.
        package var name: String?
        package var about = ""
        package var enabled = true
        package var group: String?
        package var lost: FlowLoss?
        package var leftBehind: [String]?
        /// The keys this Drakkar does not know, written back as they were.
        package var otherFields: [String: JSONValue] = [:]

        package init(path: String) {
            self.path = path
        }

        package init(_ line: FlowLine) {
            path = line.id
            name = line.title.isEmpty || line.title == line.place.name ? nil : line.title
            about = line.about
            enabled = line.enabled
            group = line.group
            lost = line.lost
            leftBehind = line.leftBehind
        }
    }

    package var name: String
    package var items: [Item]
    package var groups: [FlowGroup]
    package var otherGroupFields: [String: [String: JSONValue]] = [:]

    /// The keys of `flow.json` this Drakkar does not know, written back as they were.
    package var otherFields: [String: JSONValue] = [:]

    package init(name: String, items: [Item] = [], groups: [FlowGroup] = []) {
        self.name = name
        self.items = items
        self.groups = groups
    }

    /// Says of `line` what it is now, at the end when `flow.json` did not name it.
    package mutating func put(_ line: FlowLine) {
        var item = Item(line)
        guard let index = items.firstIndex(where: { $0.path == line.id }) else {
            items.append(item)
            return
        }
        item.otherFields = items[index].otherFields
        items[index] = item
    }
}
