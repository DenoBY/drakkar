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

    package var version: AgentVersion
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
