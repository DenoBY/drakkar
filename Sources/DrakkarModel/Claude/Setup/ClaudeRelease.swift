/// A version of Claude Code, such as `2.1.319`.
package struct ClaudeVersion: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The numbers between the dots.
    package let parts: [Int]

    /// Reads a version: plain, or the first word of what `claude --version` prints (`2.1.319 (Claude Code)`).
    ///
    /// - Returns: `nil` for anything but numbers between dots.
    package init?(_ text: String) {
        guard let word = text.split(separator: " ").first else { return nil }
        let parts = word.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count >= 2, parts.count <= 4, parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        self.parts = parts.compactMap(\.self)
    }

    package var description: String { parts.map(String.init).joined(separator: ".") }

    package static func < (lhs: ClaudeVersion, rhs: ClaudeVersion) -> Bool {
        for (left, right) in zip(lhs.parts, rhs.parts) where left != right {
            return left < right
        }
        return lhs.parts.count < rhs.parts.count
    }

    package init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let version = ClaudeVersion(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a version"))
        }
        self = version
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// What Claude Code's release server publishes of a version, as its own installer reads it:
/// `<base>/<version>/manifest.json`, with each platform's binary at `<base>/<version>/<platform>/<binary>`.
package struct ClaudeReleaseManifest: Decodable, Hashable, Sendable {
    /// One platform's binary in a release.
    package struct Platform: Decodable, Hashable, Sendable {
        /// The binary's file name.
        package var binary: String
        /// Its SHA-256, lowercase hex.
        package var checksum: String
        /// Its size in bytes.
        package var size: Int
    }

    package var version: ClaudeVersion
    /// The binaries by platform, such as `linux-arm64-musl`.
    package var platforms: [String: Platform]

    /// Where Claude Code's own installer downloads from.
    package static let base = "https://downloads.claude.ai/claude-code-releases"

    /// The platform's name in the manifest, `nil` for a CPU Claude Code has no build for.
    ///
    /// - Parameters:
    ///   - arch: The CPU as Linux names it: `aarch64` or `x86_64`.
    ///   - musl: Whether the machine's C library is musl, as on Alpine.
    /// - Returns: The name, such as `linux-arm64-musl`, or `nil`.
    package static func linuxPlatform(arch: String, musl: Bool) -> String? {
        let cpu: String
        switch arch {
        case "aarch64", "arm64": cpu = "arm64"
        case "x86_64", "amd64": cpu = "x64"
        default: return nil
        }
        return "linux-\(cpu)" + (musl ? "-musl" : "")
    }
}
