import DrakkarModel
import Foundation

/// A row of what a line's file says, `matcher` — `Edit|Write`: the key and the value as the file has them.
///
/// Drakkar knows none of the agent's keys, so a key the agent gets tomorrow shows as the ones of today do.
package struct FlowFileField: Sendable, Hashable {
    /// Empty when the row goes on with the key above it.
    package var key: String
    package var value: String

    package init(_ key: String, _ value: String) {
        self.key = key
        self.value = value
    }

    package static func all(of line: FlowLine) -> [FlowFileField] {
        [FlowFileField("file", line.place.mainPath)]
            + (line.kind == .hook ? hooks(in: line.text) : header(of: line.text))
    }

    /// The events of a hook with their matchers, `PreToolUse · Edit|Write, Bash`; empty for another line, and for a
    /// hook that has none yet.
    static func events(of line: FlowLine) -> [String] {
        guard line.kind == .hook, let events = try? FlowFile.hooks(in: line.text).events else { return [] }
        return inOrder(events, of: line.text).map { event, entries in
            var matchers: [String] = []
            for matcher in (entries.arrayValue ?? []).compactMap({ $0["matcher"]?.stringValue })
            where !matcher.isEmpty && !matchers.contains(matcher) { matchers.append(matcher) }
            return matchers.isEmpty ? event : "\(event) · \(matchers.joined(separator: ", "))"
        }
    }

    // MARK: - hook.json

    /// What the hooks of a `hook.json` say: a key all of them have alike once, those that tell them apart one row a
    /// hook.
    private static func hooks(in text: String) -> [FlowFileField] {
        guard let read = try? FlowFile.hooks(in: text) else { return [] }
        let others = inOrder(read.other, of: text).map { FlowFileField($0, words(of: $1)) }
        return others + rows(of: inOrder(read.events, of: text).flatMap { handlers(at: $0, $1, of: text) })
    }

    /// Each hook of `event` as its keys: the event, what the entry it is in says, what it says itself.
    private static func handlers(at event: String, _ entries: JSONValue, of text: String) -> [[FlowFileField]] {
        let event = FlowFileField("event", event)
        guard let entries = entries.arrayValue, !entries.isEmpty else { return [[event]] }
        return entries.flatMap { entry -> [[FlowFileField]] in
            guard var keys = entry.objectValue else { return [[event, FlowFileField("hooks", words(of: entry))]] }
            let inside = keys["hooks"]?.arrayValue?.compactMap(\.objectValue)
            if inside != nil { keys["hooks"] = nil }
            let shared = [event] + fields(of: keys, in: text)
            guard let inside, !inside.isEmpty else { return [shared] }
            return inside.map { shared + fields(of: $0, in: text) }
        }
    }

    private static func rows(of hooks: [[FlowFileField]]) -> [FlowFileField] {
        guard let first = hooks.first, hooks.count > 1 else { return hooks.first ?? [] }
        let alike = Set(first).filter { field in hooks.allSatisfy { $0.contains(field) } }
        var keys: [String] = []
        for field in hooks.joined() where !keys.contains(field.key) { keys.append(field.key) }
        let apart = hooks.map { $0.filter { !alike.contains($0) } }
        var rows: [FlowFileField] = []
        var toldApart = false
        for key in keys {
            if let field = first.first(where: { $0.key == key && alike.contains($0) }) {
                rows.append(field)
            } else if !toldApart {
                toldApart = true
                rows += apart.map { row($0, startingAt: key) }
            }
        }
        for index in rows.indices.dropFirst().reversed() where rows[index].key == rows[index - 1].key {
            rows[index].key = ""
        }
        return rows
    }

    private static func row(_ fields: [FlowFileField], startingAt key: String) -> FlowFileField {
        guard let first = fields.first else { return FlowFileField(key, "—") }
        let rest = fields.dropFirst().map { "\($0.key) \($0.value)" }
        return FlowFileField(first.key, ([first.value] + rest).joined(separator: " · "))
    }

    private static func fields(of object: [String: JSONValue], in text: String) -> [FlowFileField] {
        inOrder(object, of: text).map { FlowFileField($0, words(of: $1)) }
    }

    /// The members of `object` in the order the file first names their keys, which a decoded object lost.
    private static func inOrder(_ object: [String: JSONValue], of text: String) -> [(String, JSONValue)] {
        let places = object.keys.map { key in (key, text.range(of: "\"\(key)\"")?.lowerBound ?? text.endIndex) }
        return places.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.compactMap { key, _ in object[key].map { (key, $0) } }
    }

    private static func words(of value: JSONValue) -> String {
        if let text = value.text { return text }
        if let items = value.arrayValue, items.allSatisfy({ $0.text != nil }) {
            return items.compactMap(\.text).joined(separator: ", ")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    }

    // MARK: - Markdown

    /// The keys of the `---` header of `text`; a value of several lines as it is written.
    private static func header(of text: String) -> [FlowFileField] {
        let lines = text.replacing("\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
            let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return [] }
        let read = Frontmatter.split(text).0
        struct Key {
            var name: String
            var rest: String
            var block: [String] = []
        }
        var keys: [Key] = []
        for line in lines[1..<end] {
            let startsKey = line.first.map { !$0.isWhitespace && $0 != "-" && $0 != "#" } ?? false
            if startsKey, let colon = line.firstIndex(of: ":"), read.keys.contains(String(line[..<colon])) {
                let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                keys.append(Key(name: String(line[..<colon]), rest: rest))
            } else if !keys.isEmpty, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                keys[keys.count - 1].block.append(line)
            }
        }
        return keys.map { key in
            let isNested = key.rest.isEmpty && !key.block.isEmpty
            let value = isNested ? key.block.joined(separator: "\n") : read.value(key.name) ?? key.rest
            return FlowFileField(key.name, value)
        }
    }
}
