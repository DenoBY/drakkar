import Darwin
import DrakkarProtocol
import Foundation
import os

/// The way to a machine that `RemoteHostClient` keeps open: a fresh transport on each connect.
package protocol RemoteLink: Sendable {
    /// Opens a transport to the machine's host.
    ///
    /// - Returns: The transport.
    /// - Throws: `SSHFailure` when the machine cannot be reached or signed in to.
    func open() async throws(SSHFailure) -> any HostTransport

    /// Tells why a transport from `open()` ended, and leaves the link ready for the next `open()`.
    ///
    /// - Parameter transport: The transport that ended.
    /// - Returns: Why it ended; `nil` when the host just closed it.
    func ended(_ transport: any HostTransport) async -> SSHFailure?

    /// Closes the link: Drakkar's own master exits.
    func close() async
}

/// ssh to one machine: a ControlMaster that signs in once, and a channel over it for each connect.
///
/// - The master is the user's own when one is alive for the host (its `ControlPath` from
///   `~/.ssh/config`); Drakkar never stops it. Otherwise Drakkar starts one in the foreground with its
///   socket in the private folder, and stops it with the link.
/// - Prompts of the sign-in (host key, password, code) go to `prompts` through askpass; channels
///   never prompt.
package actor SSHConnection: RemoteLink {
    private let target: SSHTarget
    private let command: RemoteCommand
    private let options: SSHOptions
    private let directory: PrivateDirectory
    private let askpass: AskpassServer
    private let prompts: AskpassHandler
    /// The master Drakkar started, while it runs.
    private var ownControl: SSHProcess?
    /// The socket of the master in use.
    private var controlPath: String?
    /// Whether the master in use is the user's.
    package private(set) var usesUsersControl = false
    /// Counts `close()` calls, so a sign-in that a close overtook does not keep its master.
    private var generation = 0
    private static let log = Logger(subsystem: "dev.drakkar", category: "ssh")

    /// Creates the link; nothing runs until `open()`.
    ///
    /// - Parameters:
    ///   - target: The machine.
    ///   - command: What the channel runs on the machine: `drakkar-host proxy --stdio` of this build.
    ///   - options: The ssh program, config and timings.
    ///   - directory: The private folder for control sockets.
    ///   - askpass: Where ssh's prompts arrive.
    ///   - prompts: Shows a prompt of this machine and waits for the user.
    package init(
        target: SSHTarget,
        command: RemoteCommand,
        options: SSHOptions = SSHOptions(),
        directory: PrivateDirectory,
        askpass: AskpassServer,
        prompts: @escaping AskpassHandler
    ) {
        self.target = target
        self.command = command
        self.options = options
        self.directory = directory
        self.askpass = askpass
        self.prompts = prompts
    }

    // MARK: - Link

    package func open() async throws(SSHFailure) -> any HostTransport {
        let controlPath = try await signIn()
        let arguments = SSHArguments.channel(target, options, controlPath: controlPath, command: command)
        do {
            return SSHTransport(
                process: try SSHProcess(
                    executable: options.executable,
                    arguments: arguments,
                    environment: Self.environment(),
                    stdio: true
                )
            )
        } catch {
            throw .local(error)
        }
    }

    package func ended(_ transport: any HostTransport) async -> SSHFailure? {
        guard let transport = transport as? SSHTransport else { return nil }
        // Closing a channel stops its ssh within two seconds, so the exit comes after the mark.
        let status = await transport.process.status(waitingUpTo: .seconds(3))
        guard let status, !transport.closedHere else {
            // The protocol gave up on a channel that was still open: the handshake or the heartbeat
            // went unanswered. The master's connection may be dead while its socket still answers.
            transport.process.terminate()
            await stopOwnControl()
            return .timedOut
        }
        if status == 0 { return nil }
        return SSHFailure.classify(
            status: status,
            stderr: await transport.process.stderrText(waitingUpTo: .seconds(1)),
            promptCancelled: false
        )
    }

    package func close() async {
        generation += 1
        await stopOwnControl()
    }

    // MARK: - Control connection

    /// What ssh makes of the target with the user's config.
    ///
    /// - Returns: The resolved config.
    /// - Throws: `SSHFailure.local` when `ssh -G` fails, as it does for a config with errors.
    package func resolve() async throws(SSHFailure) -> ResolvedSSHConfig {
        let run = try await Self.run(options.executable, SSHArguments.resolve(target, options))
        guard run.status == 0, let resolved = ResolvedSSHConfig(parsing: run.output) else {
            throw .local(.unreadableConfig(run.errors))
        }
        return resolved
    }

    /// Makes sure a master is up, signing in when none is.
    ///
    /// - Returns: The master's control socket.
    /// - Throws: `SSHFailure` when the sign-in fails or the task is cancelled.
    @discardableResult
    package func signIn() async throws(SSHFailure) -> String {
        if let controlPath, await isAlive(controlPath) { return controlPath }
        await stopOwnControl()
        controlPath = nil
        let resolved = try await resolve()
        // Re-check after await: another open() may have connected meanwhile.
        if let controlPath, await isAlive(controlPath) { return controlPath }
        if let userPath = resolved.controlPath, await isAlive(userPath) {
            usesUsersControl = true
            controlPath = userPath
            return userPath
        }
        usesUsersControl = false
        let ownPath = directory.file(ControlSocketName.of(target, options))
        // A master Drakkar started before it last quit is still signed in: it serves as well.
        if await isAlive(ownPath) {
            controlPath = ownPath
            return ownPath
        }
        unlink(ownPath)
        let started = generation
        let session = askpass.register(prompts)
        defer { session.end() }
        let control: SSHProcess
        do {
            control = try SSHProcess(
                executable: options.executable,
                arguments: SSHArguments.controlConnection(target, options, controlPath: ownPath, resolved: resolved),
                environment: Self.environment().merging(session.environment) { $1 },
                stdio: false
            )
        } catch {
            throw .local(error)
        }
        session.onCancel {
            control.terminate()
            _ = await control.status(waitingUpTo: .seconds(3))
        }
        // No deadline: the user may take a while over a password; ConnectTimeout bounds the network
        // and the server bounds the sign-in.
        while true {
            if control.hasExited {
                let status = await control.status()
                throw SSHFailure.classify(
                    status: status,
                    stderr: await control.stderrText(waitingUpTo: .seconds(1)),
                    promptCancelled: session.promptCancelled
                )
            }
            if access(ownPath, F_OK) == 0, await isAlive(ownPath) { break }
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                control.terminate()
                throw .cancelled
            }
        }
        // Re-check after await: a close() during the sign-in wins.
        guard generation == started else {
            control.terminate()
            throw .cancelled
        }
        ownControl = control
        controlPath = ownPath
        Self.log.info("ssh control connection \(control.processIdentifier, privacy: .public) is up")
        return ownPath
    }

    /// Stops Drakkar's master, if one is in use; the user's master is left alone.
    private func stopOwnControl() async {
        guard let path = controlPath, !usesUsersControl else { return }
        controlPath = nil
        let control = ownControl
        ownControl = nil
        _ = try? await Self.run(options.executable, SSHArguments.control("exit", target, options, controlPath: path))
        control?.terminate()
        unlink(path)
    }

    private func isAlive(_ controlPath: String) async -> Bool {
        let arguments = SSHArguments.control("check", target, options, controlPath: controlPath)
        return (try? await Self.run(options.executable, arguments).status) == 0
    }

    // MARK: - Runs

    /// The process's environment for ssh; prompts only where a session adds askpass.
    private static func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS_REQUIRE"] = "never"
        return environment.filter { !$0.key.hasPrefix("DRAKKAR_ASKPASS_") && $0.key != "SSH_ASKPASS" }
    }

    /// Runs a short ssh command that neither connects nor prompts.
    private static func run(_ executable: String, _ arguments: [String]) async throws(SSHFailure) -> ShortRun {
        let process: SSHProcess
        do {
            process = try SSHProcess(
                executable: executable,
                arguments: arguments,
                environment: environment(),
                stdio: true
            )
        } catch {
            throw .local(error)
        }
        await process.closeInput()
        var output: [UInt8] = []
        for await chunk in process.output {
            output += chunk
        }
        let status = await process.status()
        return ShortRun(
            status: status,
            output: String(printed: output),
            errors: await process.stderrText(waitingUpTo: .seconds(1))
        )
    }
}

/// How a short ssh command ended.
private struct ShortRun {
    var status: Int32
    var output: String
    var errors: String
}
