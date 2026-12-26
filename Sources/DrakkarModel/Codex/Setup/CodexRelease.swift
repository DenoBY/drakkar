#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the npm registry publishes of a version of Codex: a package for each platform, its program and what it runs
/// inside.
///
/// OpenAI's own installer answers 403 to the servers of some countries; the registry serves them.
package struct CodexRelease: Decodable, Hashable, Sendable {
    package struct Distribution: Decodable, Hashable, Sendable {
        package var tarball: String
        /// The package's digest as npm writes it: `sha512-<base64>`.
        package var integrity: String
    }

    package var version: String
    package var dist: Distribution

    package static let registry = "https://registry.npmjs.org/@openai%2fcodex"
    /// The program inside the package's folder of its platform.
    package static let program = "bin/codex"
    /// The folders above that one: `package/vendor/<platform>/`.
    package static let depth = 3

    /// The platform's name in the packages; one build serves glibc and musl alike.
    package static func linuxPlatform(arch: String) -> String? {
        switch arch {
        case "aarch64", "arm64": "linux-arm64"
        case "x86_64", "amd64": "linux-x64"
        default: nil
        }
    }

    /// The SHA-512 of the package in hex, `nil` for a digest of another kind.
    package var sha512: String? {
        let kind = "sha512-"
        guard dist.integrity.hasPrefix(kind),
            let digest = Data(base64Encoded: String(dist.integrity.dropFirst(kind.count))),
            digest.count == 64
        else { return nil }
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }
}
