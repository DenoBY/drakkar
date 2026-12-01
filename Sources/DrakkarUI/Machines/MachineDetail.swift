import DrakkarCore
import Foundation

/// What Settings › Machines knows of one machine, as last heard from it.
package struct MachineDetail: Hashable, Sendable {
    /// The system, such as `Ubuntu 24.04`.
    package var system: String?
    /// `x86_64` or `aarch64`.
    package var architecture: String?
    /// The ssh port, when the address shows it.
    package var port: Int?
    /// The machine is a host of `~/.ssh/config`.
    package var fromSSHConfig = false
    /// The host's build, such as `0.1.0 (1842)`.
    package var hostVersion: String?
    /// How long the host has run, such as `3 days`; `nil` offline.
    package var uptime: String?
    package var workingAgents = 0
    /// When this was last heard, for an offline machine, such as `14:02`.
    package var asOf: String?
    /// The update of the host under way: from and to.
    package var updating: HostUpdate?
    /// Restart host was clicked and the new host is not up yet.
    package var restarting = false
    /// What ssh said last, for an offline machine.
    package var lastError: String?
    package var claude: ClaudeFacts?
    package var signIn: SignInFacts?
    package var git: GitFacts?
    /// `name · email` of the commits made there.
    package var commits: String?
    package var projects: [MachineProject] = []
    package var sync: SyncFacts?
    /// The server has no systemd: the host runs by itself and does not outlive the logout.
    package var noSystemd = false
    /// The server's host says its disk is nearly full.
    package var lowDisk = false
    /// How many other servers share the server's home: Remove machine deletes only the server's part of
    /// `~/.drakkar-host` then.
    package var homeSharedWith = 0
    /// Why automations' commands can't run in a sandbox there; `nil` while they can.
    package var sandbox: SandboxFacts?
    /// The step its setup was closed at, for a setup not finished.
    package var setupStep: SetupStep?
    /// The user ended the setup card on its last step: what it left undone stays so without a reminder.
    package var setupCardDone = false
    /// How long this Mac has been connected to it, such as `3 days`; `nil` while it is not.
    package var connectedFor: String?
    /// The name of the machine's own time zone, such as `Etc/UTC`; `nil` when it did not tell.
    package var timeZone: String?

    package init() {}

}

/// What keeps automations' commands from Claude Code's sandbox on a server, as its panel says it.
package struct SandboxFacts: Hashable, Sendable {
    /// The first cause, such as `AppArmor blocks bubblewrap`.
    package var reason: String
    /// What it means there, or why nothing here fixes it.
    package var note: String
    /// True when one command fixes it: `Fix on server…`.
    package var isFixable: Bool

    package init(reason: String, note: String, isFixable: Bool) {
        self.reason = reason
        self.note = note
        self.isFixable = isFixable
    }
}

/// The update of a host under way.
package struct HostUpdate: Hashable, Sendable {
    package var from: String
    package var to: String
    /// The share done, 0 to 1; `nil` while the update does not tell it.
    package var share: Double?

    package init(from: String, to: String, share: Double? = nil) {
        self.from = from
        self.to = to
        self.share = share
    }
}

/// Claude Code on a machine.
package struct ClaudeFacts: Hashable, Sendable {
    package var version: String
    /// Whether it is the version this Mac runs; `false` while that is not known.
    package var sameAsThisMac = true
    /// The version this Mac runs: the same, or the one the server is brought up to.
    package var updatingTo: String?
    /// The user's own claude on this Mac, where it is, such as `~/.local/bin`.
    package var ownPath: String?

    package init(version: String, sameAsThisMac: Bool = true, updatingTo: String? = nil, ownPath: String? = nil) {
        self.version = version
        self.sameAsThisMac = sameAsThisMac
        self.updatingTo = updatingTo
        self.ownPath = ownPath
    }
}

/// The Claude sign-in of a machine's agents.
package struct SignInFacts: Hashable, Sendable {
    package var method: ClaudeSignInMethod
    /// The account, for the Claude account.
    package var account: String?
    /// The end of a setup-token, such as `3 Sep 2027`.
    package var until: String?
    /// Days left of a setup-token close to its end.
    package var daysLeft: Int?
    /// The day the sign-in expired.
    package var expiredOn: String?

    package init(
        method: ClaudeSignInMethod,
        account: String? = nil,
        until: String? = nil,
        daysLeft: Int? = nil,
        expiredOn: String? = nil
    ) {
        self.method = method
        self.account = account
        self.until = until
        self.daysLeft = daysLeft
        self.expiredOn = expiredOn
    }
}

/// How a server reaches git hostings.
package struct GitFacts: Hashable, Sendable {
    /// The hostings that refused the server's key, as Check access or the look at its places' origins found.
    package var refused: [String]
    /// The origin of a project there the server cannot reach.
    package var unreachableOrigin: String?
    /// Whether the server has its key: the setup's Git access makes it.
    package var hasKey: Bool

    package init(refused: [String] = [], unreachableOrigin: String? = nil, hasKey: Bool = true) {
        self.refused = refused
        self.unreachableOrigin = unreachableOrigin
        self.hasKey = hasKey
    }

    /// A server without its key yet.
    package static let noKey = GitFacts(hasKey: false)
}

/// A project's place on a machine.
package struct MachineProject: Hashable, Sendable {
    package var name: String
    package var path: String
    /// Its workspaces there; `nil` for a project not open, whose list the window does not read.
    package var workspaces: Int?
    /// The project's folder on this Mac, which Remove… names; `nil` for none.
    package var root: URL?

    package init(name: String, path: String, workspaces: Int?, root: URL? = nil) {
        self.name = name
        self.path = path
        self.workspaces = workspaces
        self.root = root
    }

    /// Whether the project is open in a window: one that is not shows dimmed.
    package var isOpen: Bool { workspaces != nil }
}

/// What this Mac syncs to a server.
package struct SyncFacts: Hashable, Sendable {
    package var connections: Bool
    /// How many connections are there; `nil` until a sync tells.
    package var synced: Int?
    package var instructions: Bool

    package init(connections: Bool, synced: Int? = nil, instructions: Bool) {
        self.connections = connections
        self.synced = synced
        self.instructions = instructions
    }
}

/// A line of the machine's panel: a label, its value lines, links at the end.
package struct MachineFactRow: Identifiable, Hashable, Sendable {
    /// A piece of a value line.
    package struct Span: Hashable, Sendable {
        /// The colour and font of the piece.
        package enum Look: Hashable, Sendable {
            case body, muted, mono, ok, bad, attention
            /// Dimmed, as a project not open; `faintMono` its folder.
            case faint, faintMono
        }

        package var text: String
        package var look: Look
        /// The tooltip of the piece alone, such as `not open` on a project's name.
        package var tip: String?

        package init(_ text: String, _ look: Look = .body, tip: String? = nil) {
            self.text = text
            self.look = look
            self.tip = tip
        }

        /// The piece as a value last known shows it: muted, a folder and a dimmed piece as they are.
        var asLastKnown: Span {
            switch look {
            case .body, .ok, .bad, .attention: Span(text, .muted, tip: tip)
            case .muted, .mono, .faint, .faintMono: self
            }
        }
    }

    /// An action at the end of the line.
    package struct Link: Hashable, Sendable {
        package var title: String
        package var action: MachineAction

        package init(_ title: String, _ action: MachineAction) {
            self.title = title
            self.action = action
        }
    }

    package var label: String
    package var lines: [[Span]]
    package var links: [Link]
    /// A link after each value line, by the line's index; none for a line without one.
    package var lineLinks: [Link?] = []
    /// A status line under the value lines, a dot and words, such as the last check of the proxy.
    package var status: ProxyStatus?

    package var id: String { label }

    package init(_ label: String, lines: [[Span]], links: [Link] = []) {
        self.label = label
        self.lines = lines
        self.links = links
    }

    /// The row as a machine that is not connected shows it: its values as last known, muted.
    var asLastKnown: MachineFactRow {
        var row = self
        row.lines = lines.map { $0.map(\.asLastKnown) }
        return row
    }
}

/// The box over a machine's panel: why it is offline, what broke, the update under way.
package struct MachineBanner: Hashable, Sendable {
    /// A plain frame, the red box of an error, or a red line over what a server printed.
    package enum Look: Hashable, Sendable {
        case plain, error
        /// The red sentence on the panel's own background and the output under it, with Copy.
        case output(String)
    }

    package var look: Look
    /// The heading; `nil` for a box that is only its sentence and button.
    package var title: String?
    package var text: String
    /// The update's share done, for a progress bar.
    package var share: Double?
    package var action: MachineFactRow.Link?
    /// A link after the action, such as `Remove machine…`: it works while the machine is not connected too.
    package var other: MachineFactRow.Link?
    /// Whether the action is the way on, in the accent; a plain box's is secondary otherwise.
    package var leads = false
    /// Whether the box is one line: its sentence, and its action as a link at the line's end.
    package var isStrip = false
}

extension MachineSummary {
    /// Whether the links and switches of the machine's panel work now: the host they go through is connected.
    package var takesActions: Bool { kind == .thisMac || health.isConnected }

    /// The line under the machine's name in its panel: status, system, address.
    package func headline(_ detail: MachineDetail) -> String {
        // This Mac answers whenever Drakkar runs.
        var parts: [String] = [kind == .thisMac ? "always on" : health.word]
        if let system = detail.system { parts.append(system) }
        if let architecture = detail.architecture { parts.append(architecture) }
        if kind == .server {
            parts.append(detail.port.map { "\(address):\($0)" } ?? address)
        }
        if detail.fromSSHConfig { parts.append("from ~/.ssh/config") }
        return parts.joined(separator: " · ")
    }

    /// The tooltip of the machine's row and dot in the list: its status in a sentence, as the panel tells it.
    package func tooltip(_ detail: MachineDetail) -> String {
        switch health {
        case .online:
            return detail.connectedFor.map { "Online · connected \($0) ago" } ?? "Online"
        case .connecting:
            return "Connecting…"
        case .offline(let since):
            return "Offline since \(since)"
        case .updating:
            let updating = "Updating Drakkar on the server"
            return detail.updating.map { "\(updating) to \($0.to)" } ?? updating
        case .failed(.signInExpired):
            return detail.signIn?.expiredOn.map { "Claude sign-in expired on \($0)" } ?? "Claude sign-in expired"
        case .failed(.reinstalled):
            return reinstalledTitle
        case .attention, .failed:
            let word = health.word
            return word.prefix(1).uppercased() + word.dropFirst()
        }
    }

    /// The heading of a server where another Drakkar install answers than the one this Mac set up, and its tooltip.
    var reinstalledTitle: String { "New Drakkar install on \(name)" }

    /// The box over the panel, if the machine's state needs one.
    package func banner(_ detail: MachineDetail) -> MachineBanner? {
        switch health {
        case .offline(let since):
            let reason = detail.lastError.map { $0 + " " } ?? ""
            return MachineBanner(
                look: .plain,
                title: "No connection since \(since)",
                text: reason + "Drakkar retries every 30 s, and right away when this Mac wakes or the network "
                    + "changes. Agents on the server keep running.",
                action: .init("Reconnect", .reconnect(name))
            )
        case .failed(.signInExpired):
            return MachineBanner(
                look: .error,
                title: detail.signIn?.expiredOn.map { "Claude sign-in expired on \($0)" } ?? "Claude sign-in expired",
                text: "Agents on the server wait until you sign in again; their sessions are kept.",
                action: .init("Sign in again…", .signIn(name))
            )
        case .failed(.reinstalled):
            return MachineBanner(
                look: .error,
                title: reinstalledTitle,
                text: "It's not the one this Mac set up: the system was reinstalled or Drakkar's folder removed. Use "
                    + "this server to set it up again; \(name) keeps its name and sync settings.",
                action: .init("Use this server…", .askToUseServer(name)),
                other: .init("Remove machine…", .askToRemove(name))
            )
        case .updating:
            guard let update = detail.updating else { return nil }
            return MachineBanner(
                look: .plain,
                // A new install's host has no version to come from.
                title: "Updating Drakkar on the server "
                    + (update.from.isEmpty ? "to \(update.to)" : "\(update.from) → \(update.to)"),
                text: "Agents keep running: the new version takes their sessions over.",
                share: update.share
            )
        case .attention(.setupUnfinished):
            let step = detail.setupStep ?? .requirements
            return MachineBanner(
                look: .plain,
                title: nil,
                text: "Setup stopped at \(step.title). Agents can't start on the server until it's done; what's set "
                    + "up already stays.",
                action: .init("Continue setup…", .continueSetup(name)),
                leads: true
            )
        case .online, .attention:
            return setupNotDoneBanner(detail)
        case .failed(.host(let problem)):
            return hostBanner(problem)
        case .connecting:
            return nil
        }
    }

    /// The box of a host that does not work: the reason and what to do in the red box, or, with what the server
    /// printed, a red line over its output; Reconnect installs or starts the host again either way.
    private func hostBanner(_ problem: MachineHostProblem) -> MachineBanner {
        let reconnect = MachineFactRow.Link("Reconnect", .reconnect(name))
        if let output = problem.output {
            return MachineBanner(
                look: .output(output),
                title: nil,
                text: "\(problem.reason) on \(name). Agents there don't work.",
                action: reconnect
            )
        }
        let reason = problem.reason.last.map { ".!?:".contains($0) } == true ? problem.reason : problem.reason + "."
        return MachineBanner(
            look: .error,
            title: "drakkar-host doesn't work on \(name)",
            text: ([reason, "Agents there don't work."] + [problem.advice].compactMap(\.self)).joined(separator: " "),
            action: reconnect
        )
    }

    /// `Setup not finished` with Continue setup… for a server that answers while the user has not ended its setup
    /// card on the last step; what the card leaves undone is not asked for one by one.
    private func setupNotDoneBanner(_ detail: MachineDetail) -> MachineBanner? {
        guard kind == .server, !detail.setupCardDone else { return nil }
        return MachineBanner(
            look: .plain,
            title: nil,
            text: "Setup not finished",
            action: .init("Continue setup…", .continueSetup(name)),
            isStrip: true
        )
    }

    /// The lines of the machine's panel, in order.
    ///
    /// - Parameters:
    ///   - detail: What is known of the machine.
    ///   - proxy: A server's Proxy row, after Claude sign-in: This Mac's setting, so as it is now, not as last known.
    /// - Returns: The rows.
    package func rows(_ detail: MachineDetail, proxy: MachineFactRow? = nil) -> [MachineFactRow] {
        kind == .thisMac ? macRows(detail) : serverRows(detail, proxy: proxy)
    }

    private func macRows(_ detail: MachineDetail) -> [MachineFactRow] {
        var rows: [MachineFactRow] = []
        if let version = detail.hostVersion { rows.append(MachineFactRow("Drakkar", lines: [[.init(version)]])) }
        if let claude = detail.claude {
            var line: [MachineFactRow.Span] = [.init("yours · \(claude.version)")]
            if let path = claude.ownPath { line += [.init(" in "), .init(path, .mono)] }
            rows.append(MachineFactRow("Claude Code", lines: [line]))
        }
        rows.append(
            MachineFactRow(
                "Projects",
                lines: [[.init("\(detail.projects.count)"), .init(" · Welcome lists them", .muted)]]
            )
        )
        return rows
    }

    private func serverRows(_ detail: MachineDetail, proxy: MachineFactRow?) -> [MachineFactRow] {
        guard health != .attention(.setupUnfinished) else { return unfinishedRows(detail) }
        var rows: [MachineFactRow] = []
        let failed = health.tone == .error
        if let host = hostRow(detail) { rows.append(host) }
        if let claude = detail.claude, !failed {
            var lines: [[MachineFactRow.Span]] = [claudeLine(claude)]
            if let next = claude.updatingTo {
                lines.append([.init("Updating to \(next), the version on this Mac…", .muted)])
            }
            rows.append(MachineFactRow("Claude Code", lines: lines))
        }
        if let signIn = detail.signIn, signIn.expiredOn == nil {
            rows.append(signInRow(signIn))
        }
        if let git = detail.git { rows.append(gitRow(git)) }
        if let sandbox = detail.sandbox, !failed {
            rows.append(
                MachineFactRow(
                    "Sandbox for commands",
                    lines: [[.init("! \(sandbox.reason)", .attention)], [.init(sandbox.note, .muted)]],
                    links: sandbox.isFixable ? [.init("Fix on server…", .fixSandbox(name))] : []
                )
            )
        }
        if let commits = detail.commits, !failed {
            rows.append(
                MachineFactRow(
                    "Commits as",
                    lines: [[.init(commits)]],
                    links: [.init("Change…", .changeCommitIdentity(name))]
                )
            )
        }
        // Shown with none yet too: Add a project… is where a server set up without one gets its first.
        if !failed { rows.append(projectsRow(detail.projects)) }
        // Not connected, the page keeps its rows as they were last known.
        return Self.inserting(proxy, into: health.isConnected ? rows : rows.map(\.asLastKnown))
    }

    /// `rows` with the Proxy row after Claude sign-in, else after what stands before it.
    private static func inserting(_ proxy: MachineFactRow?, into rows: [MachineFactRow]) -> [MachineFactRow] {
        guard let proxy else { return rows }
        let before = ["Claude sign-in", "Claude Code", "Drakkar host"].compactMap { label in
            rows.firstIndex { $0.label == label }
        }
        var rows = rows
        rows.insert(proxy, at: before.first.map { $0 + 1 } ?? 0)
        return rows
    }

    /// Each project's place there with Remove… after it, `drakkar ~/projects/drakkar · 2 workspaces`, and Add a
    /// project… at the end; a project not open dimmed, `not open` on its name, without its workspaces; `none yet`
    /// without one.
    private func projectsRow(_ projects: [MachineProject]) -> MachineFactRow {
        var row = MachineFactRow(
            "Projects",
            lines: projects.isEmpty ? [[.init("none yet", .muted)]] : projects.map(projectLine),
            links: [.init("Add a project…", .addProject(name))]
        )
        row.lineLinks = projects.map { project in
            project.root.map { .init("Remove…", .removeFrom(project: $0, machine: name)) }
        }
        return row
    }

    private func projectLine(_ project: MachineProject) -> [MachineFactRow.Span] {
        guard let workspaces = project.workspaces else {
            return [.init(project.name, .faint, tip: "not open"), .init(" \(project.path)", .faintMono)]
        }
        let count =
            switch workspaces {
            case 0: ""
            case 1: " · 1 workspace"
            default: " · \(workspaces) workspaces"
            }
        return [.init(project.name), .init(" \(project.path)\(count)", .mono)]
    }

    /// The lines of a server whose setup was closed before its end: what the setup made, then `not yet` in grey and
    /// without links for what only the setup makes.
    private func unfinishedRows(_ detail: MachineDetail) -> [MachineFactRow] {
        var rows: [MachineFactRow] = []
        if let host = hostRow(detail) { rows.append(host) }
        if let claude = detail.claude { rows.append(MachineFactRow("Claude Code", lines: [claudeLine(claude)])) }
        rows.append(
            detail.signIn.map(signInRow) ?? MachineFactRow("Claude sign-in", lines: [[.init("not yet", .muted)]])
        )
        rows.append(
            detail.git.map(gitRow) ?? MachineFactRow("Git access", lines: [[.init("not yet", .muted)]])
        )
        rows.append(
            detail.projects.isEmpty
                ? MachineFactRow("Projects", lines: [[.init("none yet", .muted)]]) : projectsRow(detail.projects)
        )
        return rows
    }

    /// `2.1.96 · same as this Mac`.
    private func claudeLine(_ claude: ClaudeFacts) -> [MachineFactRow.Span] {
        claude.sameAsThisMac ? [.init(claude.version), .init(" · same as this Mac", .muted)] : [.init(claude.version)]
    }

    private func hostRow(_ detail: MachineDetail) -> MachineFactRow? {
        guard let version = detail.hostVersion else { return nil }
        var line = [MachineFactRow.Span(version)]
        if detail.restarting {
            line.append(.init(" · restarting…", .muted))
        } else if let asOf = detail.asOf {
            line.append(.init(" · as of \(asOf)"))
        } else if let uptime = detail.uptime {
            line.append(.init(" · up \(uptime)"))
            if detail.workingAgents > 0 {
                line.append(.init(" · \(detail.workingAgents) agent\(detail.workingAgents == 1 ? "" : "s") working"))
            }
        }
        return MachineFactRow(
            "Drakkar host",
            lines: [line],
            // Restart host waits for the restart it started.
            links: (detail.restarting ? [] : [.init("Restart host", .restartHost(name))]) + [.init("Logs", .logs(name))]
        )
    }

    private func signInRow(_ signIn: SignInFacts) -> MachineFactRow {
        var line = [MachineFactRow.Span(signIn.method.title)]
        var link = "Change…"
        if let account = signIn.account { line.append(.init(" · \(account)")) }
        if let days = signIn.daysLeft {
            line.append(.init(" · ", .muted))
            line.append(.init("expires in \(days) day\(days == 1 ? "" : "s")", .attention))
            link = "Replace token…"
        } else if let until = signIn.until {
            line.append(.init(" · until \(until)"))
        }
        return MachineFactRow("Claude sign-in", lines: [line], links: [.init(link, .signIn(name))])
    }

    private func gitRow(_ git: GitFacts) -> MachineFactRow {
        guard git.hasKey else {
            return MachineFactRow(
                "Git access",
                lines: [[.init("No key yet", .muted)]],
                links: [.init("Set up git access…", .showKey(name))]
            )
        }
        if let origin = git.unreachableOrigin {
            return MachineFactRow(
                "Git access",
                lines: [[.init("✕ ", .attention), .init("no access to origin"), .init(" · \(origin)", .muted)]],
                links: [.init("Set up git access…", .showKey(name))]
            )
        }
        // Access is checked where it is needed: when a project is added there, and by the setup card's Check access.
        return MachineFactRow(
            "Git access",
            lines: [[.init("Key for this server")]],
            links: [.init("Show key", .showKey(name))]
        )
    }
}
