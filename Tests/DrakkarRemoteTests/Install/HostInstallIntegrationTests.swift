import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

/// A machine's shell that hands the install a damaged copy: cut off halfway, as by a dropped connection, or with a
/// byte changed; the check goes through as it is.
struct DamagingShell: RemoteShell {
    enum Damage {
        case cutOff
        case changedByte
        /// The disk fills up between the check and the upload.
        case fullDisk
    }

    let shell: any RemoteShell
    let damage: Damage

    func run(_ command: RemoteCommand, input: [UInt8], limit: Duration?) async throws(SSHFailure) -> RemoteRun {
        guard !input.isEmpty else { return try await shell.run(command, input: input, limit: limit) }
        switch damage {
        case .cutOff:
            return try await shell.run(command, input: Array(input.prefix(input.count / 2)), limit: limit)
        case .changedByte:
            var changed = input
            changed[changed.count / 2] ^= 0xff
            return try await shell.run(command, input: changed, limit: limit)
        case .fullDisk:
            let fill = RemoteCommand([
                "/bin/sh", "-c", "dd if=/dev/zero of=\"$HOME/fill\" bs=1048576 2>/dev/null; true",
            ])
            _ = try await shell.run(fill, input: [], limit: nil)
            return try await shell.run(command, input: input, limit: limit)
        }
    }
}

/// An installer that counts its installs.
actor CountingInstaller: HostInstalling {
    let installer: HostInstaller
    private(set) var installs = 0

    init(_ installer: HostInstaller) {
        self.installer = installer
    }

    func installedHost() async throws(HostInstallFailure) -> InstalledHost {
        try await installer.installedHost()
    }

    func install() async throws(HostInstallFailure) {
        installs += 1
        try await installer.install()
    }
}

/// Installing and updating `drakkar-host` from the Mac on a clean server in Docker, with the real binaries.
@Suite(
    .serialized,
    .enabled("needs Docker with a running daemon (docker info)") { await DockerSSHServer.dockerAvailable() },
    .installFixture
)
struct HostInstallIntegrationTests {
    let fixture: InstallFixture
    let folder: ShortDirectory
    let askpass: AskpassServer

    init() throws {
        fixture = try #require(InstallFixture.shared)
        folder = try ShortDirectory()
        askpass = try AskpassServer.start(in: folder.directory)
    }

    func link(to server: InstallServer, build: String) throws -> SSHConnection {
        SSHConnection(
            target: try SSHTarget(host: InstallServer.host),
            command: try RemoteCommand.hostProxy(build: build),
            options: server.options,
            directory: folder.directory,
            askpass: askpass,
            prompts: { _ in .cancel }
        )
    }

    func remote(
        _ link: SSHConnection,
        installer: (any HostInstalling)?,
        build: String,
        expectedHost: HostID? = nil
    ) -> RemoteHostClient {
        var configuration = RemoteHostClient.Configuration()
        configuration.backoff = Backoff(first: .milliseconds(100))
        let client = HostClient(
            identity: HostClient.Identity(
                build: build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        return RemoteHostClient(
            client: client,
            expectedHost: expectedHost,
            link: link,
            installer: installer,
            systemEvents: TestSystemEvents(),
            configuration: configuration
        )
    }

    /// Waits until the machine is online, and tells the build that answered.
    func online(_ remote: RemoteHostClient) async -> String? {
        var build: String?
        _ = await eventually(looks: 600, every: .milliseconds(100)) {
            if case .online(let result) = await remote.status { build = result.build }
            if case .needsAttention = await remote.status { return true }
            return build != nil
        }
        return build
    }

    /// Prints what is in the host's `bin/` and `incoming/`: nothing once a failed install is over.
    static let leftInBin = "find ~/.drakkar-host/bin ~/.drakkar-host/incoming -mindepth 1 2>/dev/null; true"

    func binary(_ build: String) -> String {
        "/home/drakkar/.drakkar-host/bin/\(build)/drakkar-host"
    }

    @Test(HangGuard(looks: 900))
    func installsOnACleanServerAndConnects() async throws {
        let server = try await fixture.server()
        let build = fixture.current.build
        let link = try link(to: server, build: build)
        let installer = HostInstaller(shell: link, binaries: fixture.current)

        let before = try await installer.check()
        #expect(
            before.os == "Linux" && HostBinaries.architecture(of: before.architecture) == InstallFixture.architecture
        )
        #expect(before.cLibrary == .musl && before.home == "/home/drakkar" && before.hostFolderWritable)
        #expect(before.systemName.hasPrefix("Alpine Linux") && before.user == "drakkar")
        #expect(before.installedBuilds.isEmpty && before.installedDigest == nil)
        // Alpine has no ssh client, git or bash; there is no systemd in the container.
        #expect(before.problems.contains(.noSSH) && before.problems.contains(.noGit))
        #expect(!before.problems.contains { $0.blocksInstall })
        #expect(!before.systemd && !before.problems.contains(.noLinger))

        let remote = remote(link, installer: installer, build: build)
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        #expect(await statuses.next() == .updating)
        guard case .online(let result) = await statuses.next() else {
            Issue.record("not online: \(await remote.status)")
            await server.stop()
            return
        }
        #expect(result.build == build && result.os == "linux")
        #expect(
            try await server.run("stat -c %a '\(binary(build))' ~/.drakkar-host/bin/'\(build)' ~/.drakkar-host")
                .split(separator: "\n") == ["755", "700", "700"]
        )
        #expect(try await server.run("ls -A ~/.drakkar-host/incoming").isEmpty)
        let after = try await installer.check()
        #expect(after.installedBuilds == [build] && after.installedDigest != nil)
        #expect(try await server.processes(of: binary(build), running: "daemon").count == 1)
        await remote.stop()
        await server.stop()
    }

    @Test(HangGuard(looks: 900))
    func reconnectingDoesNotSendTheBinaryAgain() async throws {
        let server = try await fixture.server()
        let build = fixture.current.build
        let first = try link(to: server, build: build)
        let firstRemote = remote(first, installer: HostInstaller(shell: first, binaries: fixture.current), build: build)
        await firstRemote.start()
        #expect(await online(firstRemote) == build)
        await firstRemote.stop()
        let installed = try await server.run("stat -c '%i %Y' '\(binary(build))'")

        // The app again: a new link, a new installer.
        let second = try link(to: server, build: build)
        let installer = CountingInstaller(HostInstaller(shell: second, binaries: fixture.current))
        let secondRemote = remote(second, installer: installer, build: build)
        await secondRemote.start()
        #expect(await online(secondRemote) == build)
        #expect(await installer.installs == 0)
        // Asked to install all the same, it finds the same binary there and sends nothing.
        try await installer.installer.install()
        #expect(try await server.run("stat -c '%i %Y' '\(binary(build))'") == installed)
        await secondRemote.stop()
        await server.stop()
    }

    @Test(HangGuard(looks: 1200))
    func newBuildTakesOverAndTheSessionLivesOn() async throws {
        let server = try await fixture.server()
        let old = fixture.current.build
        let new = fixture.next.build
        let oldLink = try link(to: server, build: old)
        let oldRemote = remote(oldLink, installer: HostInstaller(shell: oldLink, binaries: fixture.current), build: old)
        await oldRemote.start()
        #expect(await online(oldRemote) == old)
        let params = TerminalOpenParams(
            cwd: nil,
            command: ["sh", "-c", "echo ready; exec cat"],
            environment: [:],
            size: TerminalSize(cols: 80, rows: 24)
        )
        guard case .session(let session) = try await oldRemote.client.call(.terminalOpen, params) else {
            Issue.record("No session")
            await server.stop()
            return
        }
        let oldDaemon = try await server.processes(of: binary(old), running: "daemon")
        #expect(oldDaemon.count == 1)
        // The app quits; its next build connects.
        await oldRemote.stop()

        let newLink = try link(to: server, build: new)
        let newRemote = remote(newLink, installer: HostInstaller(shell: newLink, binaries: fixture.next), build: new)
        var statuses = newRemote.statusChanges.makeAsyncIterator()
        await newRemote.start()
        #expect(await statuses.next() == .connecting)
        #expect(await statuses.next() == .updating)
        guard case .online(let result) = await statuses.next() else {
            Issue.record("not online: \(await newRemote.status)")
            await server.stop()
            return
        }
        #expect(result.build == new)
        let sessions = try await newRemote.client.call(.terminalList, Empty())
        #expect(sessions.map(\.sessionId) == [session])
        #expect(try await server.processes(of: binary(new), running: "daemon").count == 1)
        #expect(
            await eventually(looks: 100, every: .milliseconds(100)) {
                (try? await server.processes(of: binary(old), running: "daemon"))?.isEmpty == true
            }
        )
        // The session still runs from the old version: its folder stays.
        #expect(try await server.processes(of: binary(old), running: "session").count == 1)
        _ = try await newRemote.client.call(.terminalClose, TerminalCloseParams(sessionId: session))
        await newRemote.stop()
        await server.stop()
    }

    /// Waits until the machine is online, and tells the host that answered.
    func onlineHost(_ remote: RemoteHostClient) async -> InitializeResult? {
        var answer: InitializeResult?
        _ = await eventually(looks: 600, every: .milliseconds(100)) {
            if case .online(let result) = await remote.status { answer = result }
            if case .needsAttention = await remote.status { return true }
            return answer != nil
        }
        return answer
    }

    /// Prints `sent` once a binary of any build went to the server, `none` before.
    static let anyBinary = "[ -e ~/.drakkar-host/bin ] && echo sent || echo none"

    /// The server reinstalled: the next build reads whose the host folder is before it sends anything, says another
    /// host is there, and installs only once the user takes that host.
    @Test(HangGuard(looks: 1500))
    func reinstalledServerGetsNothingUntilItsHostIsTaken() async throws {
        let server = try await fixture.server()
        let old = fixture.current.build
        let new = fixture.next.build
        let oldLink = try link(to: server, build: old)
        let oldInstaller = HostInstaller(shell: oldLink, binaries: fixture.current)
        let oldRemote = remote(oldLink, installer: oldInstaller, build: old)
        await oldRemote.start()
        let first = try #require(await onlineHost(oldRemote))
        // The folder is read as the daemon reads it.
        #expect(try await oldInstaller.installedHost() == .host(first.hostId))
        await oldRemote.stop()
        for daemon in try await server.processes(of: binary(old), running: "daemon") {
            _ = try await server.run("kill -9 \(daemon)")
        }
        _ = try await server.run("rm -rf ~/.drakkar-host")

        // A clean server: no host there yet.
        let newLink = try link(to: server, build: new)
        let newInstaller = CountingInstaller(HostInstaller(shell: newLink, binaries: fixture.next))
        let newRemote = remote(newLink, installer: newInstaller, build: new, expectedHost: first.hostId)
        var statuses = newRemote.statusChanges.makeAsyncIterator()
        await newRemote.start()
        #expect(await statuses.next() == .connecting)
        #expect(await statuses.next() == .needsAttention(.wrongHost(.init(id: nil))))
        #expect(await newInstaller.installs == 0)
        #expect(try await server.run(Self.anyBinary).trimmingCharacters(in: .whitespacesAndNewlines) == "none")

        // Another Drakkar installed its host there meanwhile.
        let otherLink = try link(to: server, build: old)
        let otherInstaller = HostInstaller(shell: otherLink, binaries: fixture.current)
        let otherRemote = remote(otherLink, installer: otherInstaller, build: old)
        await otherRemote.start()
        let second = try #require(await onlineHost(otherRemote))
        #expect(second.hostId != first.hostId)
        await otherRemote.stop()
        #expect(await newRemote.attemptNow() == false)
        #expect(await newRemote.status == .needsAttention(.wrongHost(.init(id: second.hostId))))
        #expect(await newInstaller.installs == 0)
        #expect(try await server.processes(of: binary(new), running: "daemon").isEmpty)

        // Use this server: its host is updated to this build and answers with the id it had.
        #expect(await newRemote.takeHost(second.hostId))
        #expect(await newRemote.attemptNow())
        let answer = await onlineHost(newRemote)
        let taken = try #require(answer)
        #expect(taken.hostId == second.hostId && taken.build == new)
        #expect(await newInstaller.installs == 1)
        // A link in place of the file, which the daemon refuses: the folder tells nothing.
        _ = try await server.run("cd ~/.drakkar-host/state && mv host-id kept-id && ln -s kept-id host-id")
        #expect(try await newInstaller.installedHost() == .unreadable)
        _ = try await server.run("cd ~/.drakkar-host/state && rm host-id && mv kept-id host-id")
        #expect(try await newInstaller.installedHost() == .host(second.hostId))
        await newRemote.stop()
        await server.stop()
    }

    @Test(HangGuard(looks: 900))
    func damagedUploadLeavesNoVersion() async throws {
        let server = try await fixture.server()
        let build = fixture.current.build
        let link = try link(to: server, build: build)
        for damage in [DamagingShell.Damage.cutOff, .changedByte] {
            let installer = HostInstaller(shell: DamagingShell(shell: link, damage: damage), binaries: fixture.current)
            await #expect(throws: HostInstallFailure.damagedOnTheWay, "\(damage)") { try await installer.install() }
            #expect(try await server.run(Self.leftInBin).isEmpty, "\(damage)")
        }
        // The client takes a damaged copy for a network's fault and tries again by itself.
        #expect(HostInstallFailure.damagedOnTheWay.retriesOnItsOwn)
        let remote = remote(link, installer: HostInstaller(shell: link, binaries: fixture.current), build: build)
        await remote.start()
        #expect(await online(remote) == build)
        await remote.stop()
        await server.stop()
    }

    @Test(HangGuard(looks: 900))
    func fullDiskIsRefusedWithTheSpaceItTakes() async throws {
        let small = try await fixture.server(homeBytes: 16 << 20)
        let build = fixture.current.build
        let link = try link(to: small, build: build)
        let installer = HostInstaller(shell: link, binaries: fixture.current)
        #expect(try await installer.check().problems.contains(.notEnoughDisk))
        let remote = remote(link, installer: installer, build: build)
        await remote.start()
        #expect(
            await eventually(looks: 600, every: .milliseconds(100)) {
                if case .needsAttention(.install(.notEnoughSpace(let free, let needed))) = await remote.status {
                    return free < needed && free <= 16 << 20
                }
                return false
            }
        )
        await remote.stop()
        #expect(try await small.run(Self.leftInBin).isEmpty)
        await small.stop()

        // Space that runs out after the check: the write fails, and says why.
        let filling = try await fixture.server(homeBytes: 96 << 20)
        let fillingLink = try self.link(to: filling, build: build)
        let filled = HostInstaller(
            shell: DamagingShell(shell: fillingLink, damage: .fullDisk),
            binaries: fixture.current
        )
        do {
            try await filled.install()
            Issue.record("installed on a full disk")
        } catch {
            guard case .notEnoughSpace = error else {
                Issue.record("\(error)")
                await filling.stop()
                return
            }
        }
        #expect(try await filling.run(Self.leftInBin).isEmpty)
        await fillingLink.close()
        await filling.stop()
    }
}
