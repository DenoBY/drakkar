/// A version of an agent's program, such as `2.1.319`.
package struct AgentVersion: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The numbers between the dots.
    package let parts: [Int]

    /// Reads a version: plain, or the first word of what the program prints of it (`2.1.319 (Claude Code)`).
    ///
    /// - Returns: `nil` for anything but numbers between dots.
    package init?(_ text: String) {
        guard let word = text.split(separator: " ").first else { return nil }
        let parts = word.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count >= 2, parts.count <= 4, parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        self.parts = parts.compactMap(\.self)
    }

    /// The release `text` belongs to: `0.180.0` for `0.180.0-alpha.3` as well.
    package static func release(of text: String) -> AgentVersion? {
        AgentVersion(String(text.prefix { $0 != "-" }))
    }

    package var description: String { parts.map(String.init).joined(separator: ".") }

    package static func < (lhs: AgentVersion, rhs: AgentVersion) -> Bool {
        for (left, right) in zip(lhs.parts, rhs.parts) where left != right {
            return left < right
        }
        return lhs.parts.count < rhs.parts.count
    }

    package init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let version = AgentVersion(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a version"))
        }
        self = version
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
