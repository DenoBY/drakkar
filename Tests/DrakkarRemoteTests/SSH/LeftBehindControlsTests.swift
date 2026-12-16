import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

/// Masters of Drakkar's that outlive the app: their watcher, and the cleanup at launch.
extension SSHIntegrationTests {
    /// Starts a master for `host` at `socket` from a shell that exits at once, as an app that crashed leaves one:
    /// launchd is its parent.
    func leftBehindControl(_ host: String, at socket: String) async throws -> Int32 {
        let ssh = SSHArguments.quotedPath(socket)
        let line = [
            "/usr/bin/ssh", "-F", server.options.configFile ?? "", "-N", "-o", "ControlMaster=yes",
            "-o", "ControlPersist=no", "-o", "ControlPath=\(ssh)", "-o", "BatchMode=yes", "--", host,
        ]
        .map(ShellQuote.quoted).joined(separator: " ")
        _ = try await runToEnd(
            "/bin/sh",
            ["-c", line + " </dev/null >/dev/null 2>&1 &"],
            environment: DockerSSHServer.environment
        )
        var pid: Int32?
        _ = await eventually(looks: 200, every: .milliseconds(50)) {
            pid = await SSHConnection.controlProcess(at: socket, ssh: "/usr/bin/ssh")
            return pid != nil
        }
        return try #require(pid)
    }

    @Test func leftBehindControlIsClosedAtLaunchAndTheAppsOwnIsNot() async throws {
        let orphanSocket = folder.directory.file("cm" + String(repeating: "0", count: 16))
        let orphan = try await leftBehindControl(DockerSSHServer.keyHost, at: orphanSocket)
        #expect(await eventually { LeftBehindControls.parent(of: orphan) == 1 })
        #expect(LeftBehindControls.isLeftBehind(orphan))

        // A master of this process: its parent is alive.
        let link = try connection(DockerSSHServer.keyHost)
        try await link.signIn()
        let own = try controlSocket(of: DockerSSHServer.keyHost)

        #expect(await LeftBehindControls.close(in: folder.directory) == [orphanSocket])
        #expect(await eventually { kill(orphan, 0) != 0 })
        #expect(try await controlAnswers(own, host: DockerSSHServer.keyHost))
        await link.close()
    }

    @Test func signInClosesTheControlConnectionAnEarlierAppLeft() async throws {
        let socket = try controlSocket(of: DockerSSHServer.keyHost)
        let orphan = try await leftBehindControl(DockerSSHServer.keyHost, at: socket)
        let link = try connection(DockerSSHServer.keyHost)
        try await link.signIn()
        let pid = await SSHConnection.controlProcess(at: socket, ssh: "/usr/bin/ssh")
        #expect(pid != nil && pid != orphan)
        #expect(await eventually { kill(orphan, 0) != 0 })
        await link.close()
    }

    @Test func watcherClosesTheControlConnectionWhenTheAppsEndOfThePipeCloses() async throws {
        let link = try connection(DockerSSHServer.keyHost)
        try await link.signIn()
        let socket = try controlSocket(of: DockerSSHServer.keyHost)
        let control = try #require(await SSHConnection.controlProcess(at: socket, ssh: "/usr/bin/ssh"))
        // A watcher like the master's own: the end of its stdin is what an app that goes closes.
        let watcher = try #require(SSHConnection.watcher(of: socket, ssh: "/usr/bin/ssh"))
        #expect(LeftBehindControls.parent(of: watcher.processIdentifier) == getpid())
        await watcher.closeInput()
        #expect(await eventually { kill(control, 0) != 0 })
        #expect(await watcher.status() == 0)
        await link.close()
    }
}
