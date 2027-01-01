import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

struct SSHArgumentsTests {
    static let sample = """
        user deno
        hostname 10.0.0.5
        port 2222
        controlpath none
        connecttimeout none
        identityfile ~/.ssh/id_ed25519
        identityfile ~/.ssh/id_rsa
        proxyjump bastion
        """

    static func resolved() throws -> ResolvedSSHConfig {
        try #require(ResolvedSSHConfig(parsing: sample))
    }

    @Test func readsSSHDashG() throws {
        let config = try Self.resolved()
        #expect(config.hostName == "10.0.0.5" && config.user == "deno" && config.port == 2222)
        #expect(config.controlPath == nil && config.connectTimeout == nil)
        #expect(config.identityFiles == ["~/.ssh/id_ed25519", "~/.ssh/id_rsa"])
        #expect(config.proxyJump == "bastion")

        let own = ResolvedSSHConfig(parsing: "hostname h\ncontrolpath /Users/me/.ssh/cm-abc\nconnecttimeout 7\n")
        #expect(own?.controlPath == "/Users/me/.ssh/cm-abc" && own?.connectTimeout == 7 && own?.port == 22)
        #expect(ResolvedSSHConfig(parsing: "user deno\n") == nil)
    }

    @Test func controlConnectionRunsInTheForegroundWithItsSocketAndKeepalive() throws {
        let target = try SSHTarget(host: "dev-1")
        let arguments = SSHArguments.controlConnection(
            target,
            SSHOptions(),
            controlPath: "/tmp/d/cm1",
            resolved: try Self.resolved()
        )
        #expect(arguments.first == "-N")
        #expect(arguments.suffix(2) == ["--", "dev-1"])
        let options = Self.options(arguments)
        #expect(options["ControlMaster"] == "yes" && options["ControlPersist"] == "no")
        #expect(options["ControlPath"] == "\"/tmp/d/cm1\"")
        #expect(options["ServerAliveInterval"] == "5" && options["ServerAliveCountMax"] == "3")
        #expect(options["ConnectTimeout"] == "15")
        #expect(options["ForwardAgent"] == "no" && options["ClearAllForwardings"] == "yes")
        #expect(options["RemoteCommand"] == "none")
        // A config with ForkAfterAuthentication would take the master out of Drakkar's hands.
        #expect(options["ForkAfterAuthentication"] == "no")
    }

    @Test func theConfigsOwnConnectTimeoutStays() throws {
        let target = try SSHTarget(host: "dev-1")
        var resolved = try Self.resolved()
        resolved.connectTimeout = 40
        let arguments = SSHArguments.controlConnection(
            target,
            SSHOptions(),
            controlPath: "/tmp/d/cm1",
            resolved: resolved
        )
        #expect(Self.options(arguments)["ConnectTimeout"] == nil)
    }

    @Test func channelNeverPromptsAndRunsOnlyItsCommand() throws {
        let target = try SSHTarget(host: "box", user: "ci", port: 2200)
        let command = try RemoteCommand.hostProxy(build: "42")
        let arguments = SSHArguments.channel(target, SSHOptions(), controlPath: "/tmp/d/cm1", command: command)
        #expect(Array(arguments.prefix(5)) == ["-l", "ci", "-p", "2200", "-T"])
        #expect(arguments.suffix(3) == ["--", "box", command.line])
        let options = Self.options(arguments)
        #expect(options["ControlMaster"] == "no" && options["BatchMode"] == "yes")
        #expect(options["RequestTTY"] == "no" && options["RemoteCommand"] == "none")
        #expect(options["StdinNull"] == "no" && options["SessionType"] == "default")
    }

    @Test func chosenKeyFileIsTheOnlyOneOffered() throws {
        let target = try SSHTarget(host: "box", identityFile: "/Users/me/keys/50%/id")
        let arguments = SSHArguments.resolve(target, SSHOptions())
        #expect(arguments == ["-i", "/Users/me/keys/50%%/id", "-o", "IdentitiesOnly=yes", "-G", "--", "box"])
    }

    @Test func configFileReplacesTheUsersConfig() throws {
        var options = SSHOptions()
        options.configFile = "/tmp/test_config"
        let arguments = SSHArguments.control("check", try SSHTarget(host: "box"), options, controlPath: "/a b/\"c\"")
        #expect(
            arguments == ["-F", "/tmp/test_config", "-o", "ControlPath=\"/a b/\\\"c\\\"\"", "-O", "check", "--", "box"]
        )
    }

    @Test func controlSocketNamesAreShortAndStable() throws {
        let options = SSHOptions()
        let one = ControlSocketName.of(try SSHTarget(host: "dev-1", user: "a"), options)
        #expect(one == ControlSocketName.of(try SSHTarget(host: "dev-1", user: "a"), options))
        #expect(one != ControlSocketName.of(try SSHTarget(host: "dev-1", user: "b"), options))
        // Another key or config signs in another way: its master is another one.
        #expect(one != ControlSocketName.of(try SSHTarget(host: "dev-1", user: "a", identityFile: "/k"), options))
        var withConfig = options
        withConfig.configFile = "/tmp/config"
        #expect(one != ControlSocketName.of(try SSHTarget(host: "dev-1", user: "a"), withConfig))
        #expect(one.count == ControlSocketName.length)
    }

    @Test func eachDataFolderHasItsOwnSocketFolder() throws {
        let first = PrivateDirectory.defaultPath(forDataFolder: "/Users/me/Library/Application Support/Drakkar")
        let second = PrivateDirectory.defaultPath(forDataFolder: "/Users/me/drakkar-dev")
        #expect(first != second)
        #expect(first == PrivateDirectory.defaultPath(forDataFolder: "/Users/me/Library/Application Support/Drakkar"))
        #expect(first.utf8.count + 1 + ControlSocketName.length <= PrivateDirectory.socketPathLimit)
    }

    /// The `-o name=value` pairs of an argument list.
    static func options(_ arguments: [String]) -> [String: String] {
        var options: [String: String] = [:]
        for (index, argument) in arguments.enumerated() where argument == "-o" && index + 1 < arguments.count {
            let pair = arguments[index + 1].split(separator: "=", maxSplits: 1)
            options[String(pair[0])] = String(pair[1])
        }
        return options
    }
}

struct RemoteCommandTests {
    @Test func quotesEveryWordForTheRemoteShell() {
        #expect(
            RemoteCommand(["printf", "%s", "it's $HOME; rm -rf /"]).line == "'printf' '%s' 'it'\\''s $HOME; rm -rf /'"
        )
    }

    @Test func hostProxyNamesThisBuildsFolder() throws {
        #expect(
            try RemoteCommand.hostProxy(build: "1.4.0-42").line
                == "'/bin/sh' '-c' 'p=$HOME/.drakkar-host/bin/$1/drakkar-host; shift; [ -x \"$p\" ] || exit 127; "
                + "exec \"$p\" \"$@\"' 'sh' '1.4.0-42' 'proxy' '--stdio'"
        )
        for build in ["", "../x", "a b", "1;rm", "$(id)", ".hidden"] {
            #expect(throws: RemoteCommandError(build: build)) { try RemoteCommand.hostProxy(build: build) }
            #expect(throws: RemoteCommandError(build: build)) { try RemoteCommand.hostRestart(build: build) }
            #expect(throws: RemoteCommandError(build: build)) {
                try RemoteCommand.hostDevices(build: build, owner: "1a")
            }
        }
    }

    /// The login shells of servers: csh and tcsh say 1 for a program that is not there, which would not install it.
    static let loginShells = ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/csh", "/bin/tcsh"]

    @Test(arguments: loginShells)
    func hostMissingFromTheBuildsFolderExits127InAnyLoginShell(shell: String) async throws {
        let home = try TempFolder()
        for command in [
            try RemoteCommand.hostProxy(build: "1.4.0-42"), try RemoteCommand.hostRestart(build: "1.4.0-42"),
            try RemoteCommand.hostDevices(build: "1.4.0-42", owner: "1a"),
        ] {
            let run = try await runToEnd(shell, ["-c", command.line], environment: Self.environment(home))
            #expect(run.status == 127, "\(command.line)")
            #expect(SSHFailure.classify(status: run.status, stderr: "", promptCancelled: false) == .commandNotFound)
        }
    }

    @Test(arguments: loginShells)
    func hostInTheBuildsFolderRunsWithItsArgumentsInAnyLoginShell(shell: String) async throws {
        let home = try TempFolder()
        try home.writeProgram("#!/bin/sh\necho \"$@\"\n", to: ".drakkar-host/bin/1.4.0-42/drakkar-host")
        let proxy = try await runToEnd(
            shell,
            ["-c", try RemoteCommand.hostProxy(build: "1.4.0-42").line],
            environment: Self.environment(home)
        )
        #expect(proxy.status == 0 && proxy.output == "proxy --stdio\n")
        let restart = try await runToEnd(
            shell,
            ["-c", try RemoteCommand.hostRestart(build: "1.4.0-42").line],
            environment: Self.environment(home)
        )
        #expect(restart.status == 0 && restart.output == "daemon --replace --detach\n")
        for forgetting in [false, true] {
            let command = try RemoteCommand.hostDevices(build: "1.4.0-42", owner: "1a", forgetting: forgetting)
            let devices = try await runToEnd(shell, ["-c", command.line], environment: Self.environment(home))
            #expect(devices.output == "devices \(forgetting ? "--forget" : "--owner") 1a\n")
        }
    }

    static func environment(_ home: TempFolder) -> [String: String] {
        ["HOME": home.url.path(percentEncoded: false), "PATH": "/usr/bin:/bin"]
    }
}

struct ChannelFailureTests {
    @Test func channelRefusedBySSHIsRetriedNotBlamedOnTheKeys() {
        let refused = SSHConnection.channelFailure(status: 255, stderr: "drakkar@h: Permission denied (password).")
        #expect(refused == .failed("drakkar@h: Permission denied (password)."))
        #expect(refused?.retriesOnItsOwn == true)
        #expect(SSHConnection.channelFailure(status: 127, stderr: "not found") == .commandNotFound)
        #expect(SSHConnection.channelFailure(status: 0, stderr: "") == nil)
    }

    @Test func onlyTheUsersOwnSocketInAClosedFolderIsTrusted() throws {
        let folder = try ShortDirectory()
        let path = folder.directory.file("um")
        #expect(!SSHConnection.isTrustedSocket(path))
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bound == 0)
        #expect(SSHConnection.isTrustedSocket(path))
        // A folder others may write: someone could have put the socket there.
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.directory.path)
        #expect(!SSHConnection.isTrustedSocket(path))
        try FileManager.default.setAttributes([.posixPermissions: 0o1777], ofItemAtPath: folder.directory.path)
        #expect(SSHConnection.isTrustedSocket(path))
        let file = folder.directory.file("plain")
        try Data().write(to: URL(filePath: file))
        #expect(!SSHConnection.isTrustedSocket(file))
    }
}

struct SSHFailureTests {
    @Test func readsWhySSHExited() {
        #expect(
            SSHFailure.classify(status: 127, stderr: "sh: drakkar-host: not found", promptCancelled: false)
                == .commandNotFound
        )
        #expect(
            SSHFailure.classify(
                status: 255,
                stderr: "deno@h: Permission denied (publickey,password).",
                promptCancelled: false
            )
                == .authenticationFailed
        )
        #expect(
            SSHFailure.classify(status: 255, stderr: "Host key verification failed.", promptCancelled: false)
                == .hostKeyNotTrusted
        )
        #expect(
            SSHFailure.classify(status: 255, stderr: "Host key verification failed.", promptCancelled: true)
                == .cancelled
        )
        #expect(
            SSHFailure.classify(
                status: 255,
                stderr: "@@@\nWARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!\nHost key verification failed.",
                promptCancelled: true
            ) == .hostKeyChanged
        )
        let refused = SSHFailure.classify(
            status: 255,
            stderr: "ssh: connect to host h port 22: Connection refused",
            promptCancelled: false
        )
        #expect(refused == .unreachable("ssh: connect to host h port 22: Connection refused"))
        #expect(refused.retriesOnItsOwn)
        #expect(!SSHFailure.authenticationFailed.retriesOnItsOwn && !SSHFailure.cancelled.retriesOnItsOwn)
        #expect(SSHFailure.classify(status: 1, stderr: "a\nb\nc\nd", promptCancelled: false) == .failed("b\nc\nd"))
    }
}

struct BackoffTests {
    @Test func doublesUpToTheLongestPause() {
        let backoff = Backoff()
        #expect((1...7).map { backoff.delay(after: $0) } == [1, 2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })
        #expect(backoff.delay(after: 0) == .seconds(1))
        #expect(backoff.delay(after: 1000) == .seconds(30))
    }
}
