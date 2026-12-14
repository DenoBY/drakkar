#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A skill's `SKILL.md` as the Settings page edits it: what stands in its header, and the text under it.
///
/// Only the keys asked for change; every other line of the header stays as written, so a key the page does not
/// know is neither lost nor rewritten.
package struct AutomationSkillFile: Sendable, Hashable {
    /// The name of the file in a skill's folder.
    package static let fileName = "SKILL.md"
    private static let fence = "---"

    /// The header's lines between the fences, as written.
    private var header: [String]
    /// True when the file has a header at all.
    private var hasHeader: Bool
    /// The empty line between the header and the text, kept as it was.
    private var gap: String
    /// The text under the header.
    package var body: String

    /// Reads a file; it is written back with `\n` line ends and without a byte order mark.
    package init(text: String) {
        var text = text.replacing("\r\n", with: "\n")
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let lines = text.components(separatedBy: "\n")
        guard lines.first == Self.fence, let end = lines.dropFirst().firstIndex(of: Self.fence) else {
            header = []
            hasHeader = false
            gap = ""
            body = text
            return
        }
        header = Array(lines[1..<end])
        hasHeader = true
        let rest = lines[(end + 1)...]
        let startsWithGap = rest.first == "" && rest.count > 1
        gap = startsWithGap ? "\n" : ""
        body = rest.dropFirst(startsWithGap ? 1 : 0).joined(separator: "\n")
    }

    /// Makes the file of a new skill.
    package init(name: String) {
        self.init(text: "")
        self["name"] = name
    }

    /// The file's text.
    package var text: String {
        guard hasHeader else { return body }
        return ([Self.fence] + header + [Self.fence]).joined(separator: "\n") + "\n" + gap + body
    }

    /// The value of a one-line key of the header; setting an empty one removes the key.
    package subscript(key: String) -> String {
        get {
            guard let index = line(of: key) else { return "" }
            let value = header[index].dropFirst(key.count + 1).trimming(.whitespaces)
            return Self.unquoted(value)
        }
        set {
            let range = line(of: key).map { $0..<blockEnd(from: $0) }
            let written = newValue.isEmpty ? [] : ["\(key): \(Self.quotedIfNeeded(newValue))"]
            if let range {
                header.replaceSubrange(range, with: written)
            } else {
                header += written
            }
            hasHeader = hasHeader || !header.isEmpty
        }
    }

    private func line(of key: String) -> Int? {
        header.firstIndex { $0.hasPrefix("\(key):") }
    }

    /// The line after the key at `start` and the indented lines that go on from it.
    private func blockEnd(from start: Int) -> Int {
        var end = start + 1
        while end < header.count, let first = header[end].first, first == " " || first == "\t" { end += 1 }
        return end
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else {
            return value
        }
        let inner = String(value.dropFirst().dropLast())
        guard first == "\"" else { return inner }
        return inner.replacing("\\\"", with: "\"").replacing("\\\\", with: "\\")
    }

    /// `value` as a YAML scalar: in quotes when it would read as anything else.
    private static func quotedIfNeeded(_ value: String) -> String {
        let isPlain =
            !value.contains(": ") && !value.contains(" #") && !value.hasSuffix(":")
            && value.first.map { !"#&*!|>'\"%@`[]{},-?: ".contains($0) } ?? true
        guard !isPlain else { return value }
        let escaped = value.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
