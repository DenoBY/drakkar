import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct CodexReleases: AgentReleases {
    var program: String { CodexRelease.program }

    func linuxPlatform(arch: String, musl: Bool) -> String? { CodexRelease.linuxPlatform(arch: arch) }

    func latest(_ fetch: AgentReleaseFetch) async throws(AgentSetupFailure) -> AgentVersion {
        let release = try Self.release(try await fetch("\(CodexRelease.registry)/latest"))
        guard let version = AgentVersion(release.version) else {
            throw .downloadFailed("The registry named no version.")
        }
        return version
    }

    func download(of version: AgentVersion, for platform: String, _ fetch: AgentReleaseFetch)
        async throws(AgentSetupFailure) -> AgentDownload
    {
        let data: Data
        do {
            data = try await fetch("\(CodexRelease.registry)/\(version)-\(platform)")
        } catch .downloadFailed(let reason) where reason.contains("404") {
            throw .unknownVersion(version.description)
        }
        let release = try Self.release(data)
        guard release.version == "\(version)-\(platform)", let sha512 = release.sha512 else {
            throw .downloadFailed("The release does not read.")
        }
        return AgentDownload(
            url: release.dist.tarball,
            checksum: .sha512(sha512),
            content: .archive(depth: CodexRelease.depth)
        )
    }

    private static func release(_ data: Data) throws(AgentSetupFailure) -> CodexRelease {
        do {
            return try JSONDecoder().decode(CodexRelease.self, from: data)
        } catch {
            throw .downloadFailed("The release does not read.")
        }
    }
}
