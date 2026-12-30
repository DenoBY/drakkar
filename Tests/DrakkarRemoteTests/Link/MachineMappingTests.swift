import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation
import Testing

/// How the servers' facts read on the machine screens.
@MainActor
struct MachineMappingTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let online = RemoteHostClient.Status.online(
        InitializeResult(
            hostId: HostID(rawValue: "s"),
            build: "100",
            protocolVersion: ProtocolVersion.current,
            capabilities: [],
            os: "linux",
            arch: "x86_64",
            hostTime: Timestamp(rawValue: 0),
            runId: UUID()
        )
    )

    func health(_ status: RemoteHostClient.Status, _ concerns: MachineConcerns = MachineConcerns()) -> MachineHealth {
        MachineState.health(
            of: status,
            concerns: concerns,
            lastSeen: Self.now - 600,
            now: Self.now,
            calendar: Self.calendar
        )
    }

    @Test func theClientsStatusIsTheMachinesHealthAndItsPanesLink() {
        let since = MachineTime.words(Self.now - 600, now: Self.now, calendar: Self.calendar)
        #expect(since == "07:50")
        #expect(health(.connecting) == .connecting)
        #expect(health(.reconnecting(since: Self.now)) == .connecting)
        #expect(health(.offline(since: Self.now - 600)) == .offline(since: "07:50"))
        #expect(health(.updating) == .updating)
        #expect(health(.needsAttention(.ssh(.authenticationFailed))) == .offline(since: "07:50"))
        #expect(MachineState.lastError(of: .needsAttention(.ssh(.authenticationFailed))) != nil)
        #expect(
            health(.needsAttention(.install(.noHome)))
                == .failed(
                    .host(
                        MachineHostProblem(
                            "The user has no home folder on the server.",
                            advice: "Fix it on the server, then reconnect: Drakkar installs drakkar-host again."
                        )
                    )
                )
        )
        let failed = health(.needsAttention(.install(.failed("tar: Cannot write: No space left on device"))))
        #expect(
            failed
                == .failed(
                    .host(
                        MachineHostProblem(
                            "Couldn't install drakkar-host",
                            output: "tar: Cannot write: No space left on device"
                        )
                    )
                )
        )
        #expect(health(Self.online) == .online)
        #expect(MachineTime.words(Self.now - 86_400 * 3, now: Self.now, calendar: Self.calendar) == "12 Jan 08:00")

        func link(_ status: RemoteHostClient.Status, _ concerns: MachineConcerns = MachineConcerns()) -> PaneLink? {
            MachineState.link(
                of: status,
                concerns: concerns,
                lastSeen: Self.now - 600,
                now: Self.now,
                calendar: Self.calendar
            )
        }
        #expect(link(.reconnecting(since: Self.now)) == .reconnecting)
        #expect(link(.offline(since: Self.now - 600)) == .detached(since: "07:50"))
        #expect(link(.updating) == .updating)
        #expect(link(Self.online) == nil)
        #expect(link(Self.online, MachineConcerns(signedOut: [.claude])) == .signInExpired([.claude]))
    }

    @Test func whatTheHostTellsTurnsAnOnlineMachineYellowOrRed() {
        let day: TimeInterval = 86_400
        let token = AgentAuthStatus(method: .oauthToken, signedIn: true)
        let soon = MachineConcerns(signIns: [.claude: token], tokenSince: [.claude: Self.now - 363 * day])
        #expect(health(Self.online, soon) == .attention(.signInExpiring(.claude, days: 2, method: .token)))
        let gone = MachineConcerns(signIns: [.claude: token], tokenSince: [.claude: Self.now - 366 * day])
        #expect(health(Self.online, gone) == .failed(.signInExpired([.claude])))
        let account = AgentAuthStatus(method: .account, signedIn: true, expiresAt: Self.now + day / 2)
        #expect(
            health(Self.online, MachineConcerns(signIns: [.claude: account]))
                == .attention(.signInExpiring(.claude, days: 1, method: .account))
        )
        #expect(
            health(
                Self.online,
                MachineConcerns(signIns: [.claude: AgentAuthStatus(method: .none, signedIn: false)])
            ) == .failed(.signInExpired([.claude]))
        )
        #expect(health(Self.online, MachineConcerns(troubles: [.gitAccess, .diskSpace])) == .attention(.noGitAccess))
        #expect(health(Self.online, MachineConcerns(troubles: [.diskSpace])) == .attention(.lowDisk))
        #expect(health(Self.online, MachineConcerns(setupFinished: false)) == .attention(.setupUnfinished))
        let notices = [
            HostNotice(at: Timestamp(rawValue: 0), kind: .machine, subject: "m", trouble: .gitAccess),
            HostNotice(at: Timestamp(rawValue: 0), kind: .done, subject: "a"),
        ]
        #expect(MachineConcerns.troubles(of: notices) == [.gitAccess])
    }

    @Test("One of two agents signed out leaves the machine at work, both fail it; one never signed in does not count")
    func anExpiredSignInFailsTheMachineOnceNoAgentThereWorks() {
        let works = AgentAuthStatus(method: .account, signedIn: true)
        let out = AgentAuthStatus(method: .none, signedIn: false)
        let one = MachineConcerns(signIns: [.claude: works, .codex: out])
        #expect(health(Self.online, one) == .attention(.signInExpired([.codex])))
        #expect(MachineState.link(of: Self.online, concerns: one, now: Self.now) == .signInExpired([.codex]))
        let failedTurn = MachineConcerns(signIns: [.claude: works, .codex: works], signedOut: [.codex])
        #expect(health(Self.online, failedTurn) == .attention(.signInExpired([.codex])))

        let both = MachineConcerns(signIns: [.claude: out, .codex: out])
        #expect(health(Self.online, both) == .failed(.signInExpired([.claude, .codex])))

        let skipped = MachineConcerns(signIns: [.claude: works, .codex: out], unsigned: [.codex])
        #expect(health(Self.online, skipped) == .online)
        let onlyOne = MachineConcerns(signIns: [.claude: out, .codex: out], unsigned: [.codex])
        #expect(health(Self.online, onlyOne) == .failed(.signInExpired([.claude])))
    }

    @Test func noticesAndPowerReadAsTheBellAndTheAwakeLine() {
        let away = AwaySummary(
            [
                ("dev-1", NoticeSummary(events: 9, waiting: 1)),
                ("dev-2", NoticeSummary(events: 0, waiting: 0)),
                ("dev-3", NoticeSummary(events: 3, waiting: 1)),
            ],
            since: Self.now - 600,
            now: Self.now,
            calendar: Self.calendar
        )
        #expect(away == AwaySummary(since: "07:50", events: 12, waiting: 2, machines: ["dev-1", "dev-3"]))
        #expect(away?.systemNotification.body == "12 events on your servers; 2 agents wait for an answer.")
        #expect(AwaySummary([("dev-1", NoticeSummary(events: 0, waiting: 0))], since: Self.now) == nil)

        let awake = AwakeNow(
            AwakeStatus(enabled: true, canHold: true, holding: true, agents: 2, runs: 1),
            serverAgents: [("dev-1", 3)]
        )
        #expect(awake.line == "Now: keeping this Mac awake — 2 agents working and 1 automation run going here.")
        let asked = AwakeStatus(enabled: true, canHold: true, holding: true, agents: 0, runs: 0, waiting: 2)
        #expect(AwakeNow(asked).line == "Now: keeping this Mac awake — 2 agents waiting for you here.")
        let idle = AwakeNow(
            AwakeStatus(enabled: false, canHold: true, holding: false, agents: 0, runs: 0),
            serverAgents: [("dev-1", 1)]
        )
        #expect(idle.line == "Now: nothing works on this Mac. 1 agent works on dev-1; it doesn't need this Mac awake.")
        #expect(awake.lid == .unknown)
        func lid(_ lid: MachineLid) -> AwakeNow.Lid {
            AwakeNow(AwakeStatus(enabled: true, canHold: true, holding: false, agents: 0, runs: 0, lid: lid)).lid
        }
        for (power, onBattery, enabled, sleeps) in [
            (MachinePower.battery, false, true, true), (.battery, true, true, false), (.mains, false, true, false),
            (.battery, false, false, false),
        ] {
            var status = AwakeStatus(enabled: enabled, canHold: true, holding: false, agents: 1, runs: 0)
            (status.power, status.onBattery) = (power, onBattery)
            #expect(AwakeNow(status).hasBattery && AwakeNow(status).sleepsOnBattery == sleeps)
        }
        var desktop = AwakeStatus(enabled: true, canHold: true, holding: false, agents: 0, runs: 0)
        #expect(!AwakeNow(desktop).hasBattery)
        desktop.power = .noBattery
        #expect(!AwakeNow(desktop).hasBattery)
        #expect(lid(.sleeps) == .sleeps)
        #expect(lid(.staysAwake) == .staysAwake)
        #expect(lid(.noLid) == .noLid)
    }

    @Test func originsReadAsHostings() {
        #expect(GitHostings.host(of: "git@github.com:me/a.git") == "github.com")
        #expect(GitHostings.host(of: "https://GitHub.com/me/b") == "github.com")
        #expect(GitHostings.host(of: "ssh://git@git.home.lan:2222/me/c") == "git.home.lan:2222")
        #expect(GitHostings.host(of: "ssh://git@gitlab.com:22/me/c") == "gitlab.com")
        #expect(GitHostings.host(of: "/srv/repos/x.git") == nil)
        #expect(GitHostings.host(of: "file:///srv/repos/x.git") == nil)
        // A hosting's other ssh hosts are that hosting.
        #expect(GitHostings.host(of: "git@ssh.bitbucket.org:443/team/a.git") == "bitbucket.org")
        #expect(GitHostings.host(of: "ssh://git@ssh.bitbucket.org:443/team/a.git") == "bitbucket.org")
        #expect(GitHostings.host(of: "ssh://git@SSH.GitHub.com:443/me/a.git") == "github.com")
        #expect(GitHostings.host(of: "ssh://git@altssh.gitlab.com:443/me/a.git") == "gitlab.com")
        #expect(
            GitHostings.access(.denied(message: "Permission denied (publickey)."))
                == .denied("Permission denied (publickey).")
        )
        #expect(GitHostings.access(.reachable) == .fetchAndPush)
    }

    @Test func originsOverAHostingsOtherSSHHostCountOnThatHostingOnce() {
        let hostings = GitHostings.of([
            ProjectOrigin(project: "shop", origin: "git@bitbucket.org:team/shop.git"),
            ProjectOrigin(project: "shop", origin: "ssh://git@ssh.bitbucket.org:443/team/shop-front.git"),
            ProjectOrigin(project: "crm", origin: "git@ssh.bitbucket.org:443/team/crm.git"),
            ProjectOrigin(project: "drakkar", origin: "ssh://git@ssh.github.com:443/me/drakkar.git"),
        ])
        #expect(hostings.map(\.host) == ["bitbucket.org", "github.com"])
        #expect(hostings.map(\.projects) == [["shop", "crm"], ["drakkar"]])
        #expect(hostings.first?.keysPage == "https://bitbucket.org/account/settings/ssh-keys/")
    }

    @Test func theCheckReadsAsRequirementsWithTheirCommands() throws {
        var alpine = ServerCheck.ready
        alpine.cLibrary = .musl
        alpine.systemName = "Alpine Linux v3.20"
        alpine.user = "dev"
        alpine.systemd = true
        alpine.memoryBytes = 2 << 30
        alpine.rootCertificates = false
        for tool in ["ssh", "git", "bash", "curl", "rg", "bwrap"] { alpine.tools[tool] = nil }
        let requirements = ServerRequirements(alpine, agents: [.claude])
        let lines = requirements.lines
        #expect(lines.map(\.kind) == [.system, .disk, .memory, .tools, .ssh, .git, .certificates, .linger, .sandbox])
        #expect(
            lines.map(\.verdict) == [.met, .met, .warning, .warning, .warning, .warning, .warning, .warning, .warning]
        )
        #expect(lines[0].title == "Linux x86_64" && lines[0].detail == "Alpine Linux v3.20")
        #expect(lines[2].title == "Memory: 2 GB — Claude Code needs 4 GB")
        #expect(
            lines.map(\.command) == [
                nil, nil, nil, "sudo apk add bash curl ripgrep libgcc libstdc++", "sudo apk add openssh-client",
                "sudo apk add git", "sudo apk add ca-certificates", "sudo loginctl enable-linger dev",
                "sudo apk add bubblewrap",
            ]
        )
        #expect(requirements.subtitle(address: "dev@box") == "dev@box · Alpine Linux v3.20 · x86_64")

        var ubuntu = alpine
        ubuntu.cLibrary = .glibc
        ubuntu.tools["gzip"] = nil
        let blocking = ServerRequirements(ubuntu, agents: [.claude]).lines.filter { $0.verdict == .blocking }
        #expect(blocking.map(\.kind) == [.installTools])
        #expect(blocking.first?.command == "sudo apt-get update && sudo apt-get install -y gzip coreutils")
        let curl = try #require(ServerRequirements(ubuntu, agents: [.claude]).fix(.tools))
        #expect(curl.shown == "sudo apt-get update && sudo apt-get install -y curl")
        // The package lists come first on a fresh image; the packages are the Mac's words, never the server's.
        #expect(curl.runs == ["/bin/sh", "-c", "apt-get update && exec apt-get install -y \"$@\"", "sh", "curl"])

        var unknown = alpine
        unknown.cLibrary = nil
        #expect(ServerRequirements(unknown, agents: [.claude]).fix(.git) == nil)
        var other = ServerCheck.ready
        other.architecture = "riscv64"
        #expect(ServerRequirements(other, agents: [.claude]).lines.first?.verdict == .blocking)
    }

    @Test func theMovesProgressReadsAsTheSheetsSteps() throws {
        var facts = MoveFacts(workspace: "feature", project: "drakkar", from: "This Mac", to: "dev-1", branch: "f")
        facts.agentUpdate = VersionChange(agent: .claude, from: "2.1.89", to: "2.1.90")
        let model = MoveWorkspaceModel(facts: facts, mover: IdleMover()) {}
        let relay = MoveSheetRelay(model: model, from: "This Mac", to: "dev-1")
        relay.report(.checking)
        relay.report(.updatingAgent(.claude, try #require(AgentVersion("2.1.90"))))
        #expect(model.progress[.updateAgent] == .running(0))
        relay.report(.packing)
        relay.report(.sending(part: .workspace, sent: 50, total: 200))
        #expect(model.progress[.updateAgent] == .done)
        #expect(model.progress[.send] == .running(0.25))
        relay.failed(.interrupted)
        #expect(
            model.stage
                == .failed(
                    .send,
                    reason: "A machine was not reached again in time: Retry goes on from here.",
                    output: nil
                )
        )
        model.press(.retry)
        relay.report(.sending(part: .workspace, sent: 200, total: 200))
        relay.report(.sending(part: .sessions, sent: 1, total: 2))
        #expect(model.progress[.importing] == .running(0.5))
        relay.report(.verifying)
        relay.report(.switching)
        relay.report(.cleaningUp)
        #expect(model.progress[.switchOver] == .done)
        relay.failed(.target(.offline))
        #expect(
            model.stage == .failed(.cleanUp, reason: "dev-1 stopped the move.", output: "The server is not connected.")
        )

        let other = MoveWorkspaceModel(facts: facts, mover: IdleMover()) {}
        let otherRelay = MoveSheetRelay(model: other, from: "This Mac", to: "dev-1")
        otherRelay.report(.packing)
        otherRelay.failed(.noSpace(needed: 3_000_000_000, free: 1_000_000_000))
        #expect(other.stage == .failed(.send, reason: "dev-1 has 1 GB free; the move needs about 3 GB.", output: nil))
    }

    @Test("Claude Code the move did not update tells why with its command; one the user updates gives the command")
    func aClaudeNotUpdatedTellsTheCommand() throws {
        let version = try #require(AgentVersion("2.1.96"))
        let facts = MoveFacts(workspace: "feature", project: "drakkar", from: "dev-1", to: "This Mac", branch: "f")
        let failed = MoveWorkspaceModel(facts: facts, mover: IdleMover()) {}
        MoveSheetRelay(model: failed, from: "dev-1", to: "This Mac").failed(
            .agentNotUpdated(
                .claude,
                version,
                MoveUpdateFailure(.programFailed("Error: download failed"), command: "claude install 2.1.96")
            )
        )
        #expect(
            failed.stage
                == .failed(
                    .updateAgent,
                    reason: "Claude Code 2.1.96 could not be installed on This Mac.",
                    output: "claude install 2.1.96\nError: download failed"
                )
        )
        let theirs = MoveWorkspaceModel(facts: facts, mover: IdleMover()) {}
        MoveSheetRelay(model: theirs, from: "dev-1", to: "This Mac").failed(
            .agentNotUpdated(.claude, version, MoveUpdateFailure(nil, command: "brew upgrade --cask claude-code"))
        )
        #expect(
            theirs.stage
                == .failed(
                    .updateAgent,
                    reason: "Run this on This Mac to bring Claude Code to 2.1.96, then Retry.",
                    output: "brew upgrade --cask claude-code"
                )
        )
    }

    @Test("A move that updates the target's Claude shows the step with both versions, and Send its bytes")
    func theMovesFactsFollowItsProgress() throws {
        let facts = MoveFacts(workspace: "feature", project: "drakkar", from: "This Mac", to: "dev-1", branch: "f")
        let model = MoveWorkspaceModel(facts: facts, mover: IdleMover()) {}
        let relay = MoveSheetRelay(model: model, from: "This Mac", to: "dev-1", targetVersions: [.claude: "2.1.94"])
        model.press(.confirm)
        #expect(!model.steps.contains(.updateAgent))
        relay.report(.updatingAgent(.claude, try #require(AgentVersion("2.1.96"))))
        #expect(model.facts.agentUpdate == VersionChange(agent: .claude, from: "2.1.94", to: "2.1.96"))
        #expect(model.steps.first == .updateAgent)
        relay.report(.sending(part: .workspace, sent: 2_100_000, total: 3_500_000))
        // The numbers are the user's locale's: the comparison takes either separator.
        #expect(model.facts.size.replacing(",", with: ".") == "2.1 of 3.5 MB")
        relay.report(.sending(part: .workspace, sent: 3_500_000, total: 3_500_000))
        #expect(model.facts.size.replacing(",", with: ".") == "3.5 MB")
    }

    @Test func aSandboxThatDoesNotStartNamesItsFirstCauseAndYellowsTheMachine() {
        let missing = SandboxCheck(bwrap: false, socat: false, userNamespaces: .deniedByAppArmor)
        #expect(SandboxWords.reason(missing) == "bubblewrap and socat are missing")
        #expect(SandboxWords.isFixable(missing))
        #expect(
            SandboxWords.why(missing).hasSuffix(
                "Without them automations with commands and any automation or Ask of Codex don't start; tabs work."
            )
        )
        let profile = SandboxCheck(bwrap: true, socat: true, userNamespaces: .deniedByAppArmor)
        #expect(SandboxWords.reason(profile) == "AppArmor blocks bubblewrap")
        #expect(SandboxWords.why(profile).contains("this one is for bwrap alone. Without it"))
        let sysctl = SandboxCheck(bwrap: true, socat: true, userNamespaces: .deniedBySysctl)
        #expect(SandboxWords.reason(sysctl) == "user namespaces are off")
        #expect(!SandboxWords.isFixable(sysctl))
        #expect(SandboxWords.note(sysctl).hasPrefix("Turned off by the server's owner (sysctl)."))
        let denied = SandboxCheck(bwrap: true, socat: true, userNamespaces: .denied)
        #expect(SandboxWords.reason(denied) == "bubblewrap can't start here")
        #expect(SandboxWords.note(denied).hasPrefix("bubblewrap fails on the server for a reason"))
        #expect(SandboxWords.reason(SandboxCheck(bwrap: true, socat: true, userNamespaces: .allowed)) == nil)

        let concerns = MachineConcerns(sandbox: profile)
        #expect(
            health(Self.online, concerns) == .attention(.noSandbox(reason: "AppArmor blocks bubblewrap"))
        )
        #expect(health(Self.online, concerns).word == "Sandbox for commands: AppArmor blocks bubblewrap")
    }

    @Test func theScratchWindowsLinkFollowsItsServerWhileItRunsAndIsLostWhenItsSessionEndedWithIt() {
        let now = Self.now
        let calendar = Self.calendar
        let link = { (screen: ScratchScreen, ended: Date?, health: MachineHealth?) in
            ScratchMachines.link(
                screen: screen,
                endedWithMachine: ended,
                health: health,
                now: now,
                calendar: calendar
            )
        }
        #expect(link(.running, nil, .connecting) == .reconnecting)
        #expect(link(.running, nil, .online) == nil)
        // This Mac's agent has no link.
        #expect(link(.running, nil, nil) == nil)
        #expect(link(.ended, now.addingTimeInterval(-60), .online) == .lost(at: "07:59"))
        // An agent that ended by itself is an exit.
        #expect(link(.ended, nil, .online) == nil)
        #expect(link(.starting, nil, .connecting) == nil)
    }

    @Test func aLostConnectionShowsOnlyInTheScratchTabsOfItsServer() {
        let (dev, home) = (HostID(rawValue: "h-dev"), HostID(rawValue: "h-home"))
        let (onDev, onHome, here, onGone) = (UUID(), UUID(), UUID(), UUID())
        let servers = ScratchMachines.servers(
            of: [
                ScratchTabRun(tab: onDev, machine: dev, screen: .running),
                ScratchTabRun(tab: onHome, machine: home, screen: .running),
                ScratchTabRun(tab: here, machine: nil, screen: .running),
                ScratchTabRun(tab: onGone, machine: HostID(rawValue: "h-gone"), screen: .running),
            ],
            names: [dev: "dev-1", home: "home"],
            summaries: [
                MachineSummary(name: "dev-1", address: "me@dev-1", health: .connecting),
                MachineSummary(name: "home", address: "me@home", health: .online),
            ]
        )
        #expect(
            servers == [
                onDev: ScratchTabServer(name: "dev-1", link: .reconnecting), onHome: ScratchTabServer(name: "home"),
            ]
        )
    }

    @Test func aFailedAttemptReadsInPlainWordsWithTheServersAddress() {
        let address = "root@203.0.113.148"
        func reason(_ failure: SSHFailure) -> String { MachineState.reason(of: failure, address: address) }
        let host = "ssh: connect to host 203.0.113.148 port 22: "
        #expect(reason(.unreachable(host + "Operation timed out")) == "203.0.113.148 doesn't answer")
        #expect(reason(.unreachable(host + "Connection refused")) == "SSH refused the connection")
        #expect(reason(.unreachable(host + "No route to host")) == "No network route to 203.0.113.148")
        let reset = SSHFailure.unreachable("kex_exchange_identification: read: Connection reset by peer")
        #expect(reason(reset) == "203.0.113.148 closed the connection")
        #expect(reason(.authenticationFailed) == "Sign-in key rejected")
        #expect(reason(.signInNeeded) == "Sign-in needed")
        #expect(reason(.commandNotFound) == "drakkar-host of this build is not on the server")
        #expect(reason(.timedOut) == "203.0.113.148 doesn't answer")
        let unknown = SSHFailure.unreachable("ssh: Could not resolve hostname hardbox.lan: nodename nor servname")
        #expect(MachineState.reason(of: unknown, address: "hardbox.lan") == "Host not found: hardbox.lan")
        #expect(MachineState.reason(of: .timedOut, address: "me@dev-1:2222") == "dev-1 doesn't answer")
    }

    @Test func theRetryTellsWhenItTriedWhenItTriesNextAndWhoseAttemptRuns() {
        let failedAt = Self.now - 60
        let tries = RemoteHostClient.Tries(failure: .timedOut, failedAt: failedAt, nextAt: Self.now + 24)
        let retry = MachineState.retry(
            of: tries,
            address: "root@203.0.113.148",
            now: Self.now,
            calendar: Self.calendar
        )
        let triedAt = MachineTime.words(failedAt, now: Self.now, calendar: Self.calendar)
        #expect(retry?.reason == "203.0.113.148 doesn't answer")
        #expect(retry?.triedAt == triedAt)
        #expect(retry?.timeLine(now: Self.now) == "Tried \(triedAt) · next try in 24 s")
        #expect(retry?.host == "203.0.113.148")
        #expect(MachineState.retry(of: RemoteHostClient.Tries(), address: "x") == nil)
        #expect(MachineState.retry(of: nil, address: "x") == nil)
        var running = tries
        running.attempt = .automatic
        running.nextAt = nil
        #expect(MachineState.retry(of: running, address: "x")?.timeLine(now: Self.now) == "Trying now…")
        #expect(
            MachineState.lastError(of: .offline(since: Self.now), tries: tries, address: "root@203.0.113.148")
                == "203.0.113.148 doesn't answer"
        )
        #expect(MachineState.lastError(of: Self.online, tries: tries, address: "x") == nil)
    }
}

@MainActor
private final class IdleMover: WorkspaceMoving {
    func move(stopAgent: Bool, runSetup: Bool) {}
    func cancel() {}
    func retry() {}
    func resolve(_ blocker: MoveBlocker) {}
    func addOtherWays() {}
}
