import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `gitAccess.*` against a real server's host and GitHub, by hand only.
///
/// `DRAKKAR_LIVE_GIT_HOST` is the command that runs the host's `proxy --stdio` there, words split by spaces, best in a
/// home of its own (`HOME=/tmp/…`), since the host makes its key in the home's `.ssh`. A public repository answers over
/// https; over ssh GitHub refuses a key nobody added.
@Suite("Git access on a live server", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_GIT_HOST"] != nil))
struct LiveGitAccessTests {
    @Test("The server makes its key, takes the identity, reaches a public repository and is refused over ssh")
    func setUpGitAccess() async throws {
        let command = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_GIT_HOST"])
            .split(separator: " ").map(String.init)
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-git", name: "Live git"),
                requiresExactBuild: false
            )
        )
        _ = try await client.connect(over: try ProcessTransport(command))
        let access = HostGitAccess(client: client)

        let key = try await access.createKey()
        let parts = key.publicKey.split(separator: " ")
        print("live: key \(parts.first ?? "") … \(parts.last ?? "")")
        #expect(key.publicKey.hasPrefix("ssh-ed25519 "))
        #expect(try await access.createKey() == key)
        let identity = try await access.setIdentity(name: "Drakkar Live", email: "live@example.com")
        print("live: identity \(identity)")
        #expect(identity.name != nil && identity.email != nil)

        let https = try await access.status(checking: "https://github.com/octocat/Hello-World.git").remote
        print("live: https \(String(describing: https))")
        #expect(https == .reachable)
        let scp = try await access.status(checking: "git@github.com:octocat/Hello-World.git").remote
        print("live: ssh scp-like \(String(describing: scp))")
        let ssh = try await access.status(checking: "ssh://git@github.com/octocat/Hello-World.git").remote
        print("live: ssh url \(String(describing: ssh))")
        for answer in [scp, ssh] {
            guard case .denied = answer else {
                Issue.record("GitHub took a key nobody added, or was not reached: \(String(describing: answer))")
                continue
            }
        }
        let nowhere = try await access.status(checking: "https://nowhere.invalid/a.git").remote
        print("live: nowhere \(String(describing: nowhere))")
        await client.disconnect()
    }
}
