import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

extension HostSuites {
    /// `gitAccess.*` of a server's daemon: its own key in its home's `.ssh`, the commits' identity, and
    /// `git ls-remote` over ssh to the machine's own sshd, refused until the key is added there, then reached.
    @Suite(HangGuard.linuxHost)
    struct GitAccessConformanceTests {
        @Test(arguments: HostKind.runningSessions)
        func serverReachesARemoteByItsOwnKeyOnceTheKeyIsAddedThere(kind: HostKind) async throws {
            try await kind.withFreshHost { host, _ in
                let client = HostClient(
                    identity: HostClient.Identity(
                        build: host.identity.build,
                        client: ClientInfo(kind: .mac, id: "git-access", name: "Git access"),
                        requiresExactBuild: true
                    ),
                    configuration: .linuxTests
                )
                try await client.connect(over: try await host.connect())
                let access = HostGitAccess(client: client)
                let disk = host.disk
                let root = URL(filePath: "/", directoryHint: .isDirectory)
                // The daemon's home: the test's own, not the account's.
                let home = try #require(host as? FreshLinuxHost).home.path
                let before = try await access.status()
                #expect(before.key == nil)
                #expect(before.identity == GitIdentity(name: nil, email: nil))

                let identity = try await access.setIdentity(name: "Mac User", email: "mac@example.com")
                #expect(identity == GitIdentity(name: "Mac User", email: "mac@example.com"))
                let key = try await access.createKey()
                #expect(key.publicKey.hasPrefix("ssh-ed25519 "))
                let modes = try await disk.run(
                    ["stat", "-c", "%a", "\(home)/.ssh", "\(home)/.ssh/id_ed25519"],
                    in: root
                )
                #expect(modes.output.split(separator: "\n") == ["700", "600"])

                // The machine's own sshd is the remote: a container's, whose account the test may change.
                guard disk is MachineDisk else { return }
                let repository = "/tmp/git-access-\(UUID().uuidString).git"
                #expect(try await disk.run(["git", "init", "-q", "--bare", repository], in: root).status == 0)
                let remote = "ssh://drakkar@127.0.0.1\(repository)"
                let refused = try await access.status(checking: remote).remote
                guard case .denied = refused else {
                    Issue.record("A key the machine's sshd does not know: \(String(describing: refused))")
                    return
                }
                // The user adds the key where the remote is: here, the machine's own account.
                let authorized = "/home/drakkar/.ssh/authorized_keys"
                let line = MachineDisk.quoted(key.publicKey)
                _ = try await disk.run(["sh", "-c", "printf '%s\\n' \(line) >>\(authorized)"], in: root)
                let reached = try await access.status(checking: remote).remote
                _ = try await disk.run(
                    [
                        "sh", "-c",
                        "grep -vxF \(line) \(authorized) >\(authorized).kept; "
                            + "cat \(authorized).kept >\(authorized); rm -f \(authorized).kept \(repository) -r",
                    ],
                    in: root
                )
                #expect(reached == .reachable)
                guard case .unreachable = try await access.status(checking: "https://nowhere.invalid/a.git").remote
                else {
                    Issue.record("A host that is not there was reached")
                    return
                }
                await client.disconnect()
            }
        }
    }
}
