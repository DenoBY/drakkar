import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Host file probe", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct HostFileProbeTests {
    @Test("The repositories of a folder without git come by name, as the host lists them")
    func nestedRepositoriesByName() async throws {
        let folder = try await TempRepository(initialise: false)
        for name in ["web", "api", "infra"] {
            try await TempRepository.git(
                ["init", "--quiet", folder.url.appending(path: name).path(percentEncoded: false)],
                in: folder.url
            )
        }
        let found = HostFileProbe.byName(NestedRepositories.firstLevel(in: folder.url))
        #expect(found.map(\.lastPathComponent) == ["api", "infra", "web"])
        let probe = HostFileProbe {
            DiskFiles.kind(of: $0)
        } nestedRepositories: {
            NestedRepositories.firstLevel(in: $0)
        }
        #expect(await probe.nestedRepositories(in: folder.url) == found)
    }
}
