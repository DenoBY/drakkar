import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Claude Code's release server, as its own installer reads it: the binary the release's `manifest.json` names.
struct ClaudeReleases: AgentReleases {
    var program: String { "claude" }

    func linuxPlatform(arch: String, musl: Bool) -> String? {
        ClaudeReleaseManifest.linuxPlatform(arch: arch, musl: musl)
    }

    func latest(_ fetch: AgentReleaseFetch) async throws(AgentSetupFailure) -> AgentVersion {
        let text = try await fetch("\(ClaudeReleaseManifest.base)/latest")
        guard let version = AgentVersion(text.lossyUTF8.trimming(.whitespacesAndNewlines)) else {
            throw .downloadFailed("The release server named no version.")
        }
        return version
    }

    func download(of version: AgentVersion, for platform: String, _ fetch: AgentReleaseFetch)
        async throws(AgentSetupFailure) -> AgentDownload
    {
        let data: Data
        do {
            data = try await fetch("\(ClaudeReleaseManifest.base)/\(version)/manifest.json")
        } catch .downloadFailed(let reason) where reason.contains("404") {
            throw .unknownVersion(version.description)
        }
        guard let manifest = try? JSONDecoder().decode(ClaudeReleaseManifest.self, from: data),
            manifest.version == version
        else {
            throw .downloadFailed("The release's manifest does not read.")
        }
        guard let release = manifest.platforms[platform] else { throw .unsupportedPlatform(platform) }
        return AgentDownload(
            url: "\(ClaudeReleaseManifest.base)/\(version)/\(platform)/\(release.binary)",
            size: release.size,
            checksum: .sha256(release.checksum),
            content: .program
        )
    }
}
