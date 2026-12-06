import Foundation

/// The changes of a release as drakkar.run's appcast describes them: groups such as `Fixed`, a line per change.
package struct ReleaseNotes: Sendable, Hashable {
    /// A group of changes under its heading; a release with one summary line has a group without one.
    package struct Group: Sendable, Hashable {
        package var heading: String?
        package var lines: [String]

        package init(heading: String?, lines: [String]) {
            self.heading = heading
            self.lines = lines
        }
    }

    package var groups: [Group]

    package init(groups: [Group]) {
        self.groups = groups.filter { !$0.lines.isEmpty }
    }

    /// Every change, in order.
    package var lines: [String] { groups.flatMap(\.lines) }

    package var isEmpty: Bool { groups.isEmpty }
}

extension ReleaseNotes {
    /// Reads the notes of an appcast item: the site writes `<p>summary</p>` or `<h3>Fixed</h3><ul><li>…</li></ul>`
    /// per group; plain text gives a change per line.
    ///
    /// - Parameters:
    ///   - description: The item's `<description>`.
    ///   - isPlainText: True when the item says its description is plain text.
    package init(appcastDescription description: String, isPlainText: Bool = false) {
        if isPlainText {
            let lines = description.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            self.init(groups: [Group(heading: nil, lines: lines)])
            return
        }
        var groups: [Group] = []
        var rest = Substring(description)
        while let open = rest.firstRange(of: "<") {
            rest = rest[open.upperBound...]
            guard let end = rest.firstIndex(of: ">") else { break }
            let tag = rest[..<end].lowercased()
            rest = rest[rest.index(after: end)...]
            guard ["p", "h1", "h2", "h3", "h4", "li"].contains(tag),
                let close = rest.range(of: "</\(tag)>", options: .caseInsensitive)
            else { continue }
            let text = Self.plainText(rest[..<close.lowerBound])
            rest = rest[close.upperBound...]
            guard !text.isEmpty else { continue }
            switch tag {
            case "li":
                if groups.isEmpty { groups.append(Group(heading: nil, lines: [])) }
                groups[groups.count - 1].lines.append(text)
            case "p":
                groups.append(Group(heading: nil, lines: [text]))
            default:
                groups.append(Group(heading: text, lines: []))
            }
        }
        self.init(groups: groups)
    }

    /// `html` without its tags and with its entities read, its runs of white space as one space.
    private static func plainText(_ html: Substring) -> String {
        var text = ""
        var inTag = false
        for character in html {
            switch character {
            case "<": inTag = true
            case ">" where inTag: inTag = false
            default: if !inTag { text.append(character) }
            }
        }
        return decodingEntities(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
    ]

    private static func decodingEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            guard let semicolon = after.prefix(10).firstIndex(of: ";"),
                let decoded = decode(after[..<semicolon])
            else {
                result.append("&")
                rest = after
                continue
            }
            result += decoded
            rest = after[after.index(after: semicolon)...]
        }
        return result + rest
    }

    private static func decode(_ entity: Substring) -> String? {
        if let named = entities[String(entity)] { return named }
        guard entity.hasPrefix("#") else { return nil }
        let digits = entity.dropFirst()
        let value =
            digits.hasPrefix("x") || digits.hasPrefix("X")
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
        return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}
