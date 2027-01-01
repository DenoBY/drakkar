import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation

/// The command that fixes what a server lacks: the words run with sudo, as the setup shows them and runs them.
///
/// Only Mac-side words go into the command: the user the server named is shown, and `$SUDO_USER` there runs.
package struct FixCommand: Hashable, Sendable {
    /// The command after `sudo` as the setup shows it, such as `apk add git`.
    package var words: [String]
    /// The command after `sudo` as it runs, when it differs from what is shown.
    package var runs: [String]
    /// The line the setup shows when it is more than one command after `sudo`.
    private var line: String?

    package init(_ words: [String], runs: [String]? = nil, shown line: String? = nil) {
        self.words = words
        self.runs = runs ?? words
        self.line = line
    }

    /// The line the setup shows: `sudo apk add git`.
    package var shown: String { line ?? "sudo " + words.joined(separator: " ") }

    /// The command that runs it: sudo reads the password once from stdin, and the command itself gets no stdin, so
    /// the password never reaches it when sudo asks for none.
    ///
    /// The second sudo is a child of the same shell as the first, not the shell itself: with no terminal, sudo keeps
    /// the password it read for the parent process only, and an `exec` would ask again.
    package var run: RemoteCommand {
        RemoteCommand(["/bin/sh", "-c", "sudo -S -p '' -v && sudo -n \"$@\" </dev/null", "sh"] + runs)
    }

    /// Installs `packages` with the system's package manager: apk on musl (Alpine), apt on glibc; `nil` when the
    /// C library is unknown.
    package static func install(_ packages: [String], on library: ServerCheck.CLibrary?) -> FixCommand? {
        switch library {
        case .musl: FixCommand(["apk", "add"] + packages)
        // A fresh image has no package lists: apt-get install alone finds nothing.
        case .glibc:
            FixCommand(
                ["apt-get", "install", "-y"] + packages,
                runs: ["/bin/sh", "-c", "apt-get update && exec apt-get install -y \"$@\"", "sh"] + packages,
                shown: "sudo apt-get update && sudo apt-get install -y " + packages.joined(separator: " ")
            )
        case nil: nil
        }
    }

    /// Keeps the user's systemd, and with it the host and its agents, after logout: the user signed in, shown by the
    /// name the server gave.
    package static func linger(shownAs user: String) -> FixCommand {
        FixCommand(
            ["loginctl", "enable-linger", user],
            runs: ["/bin/sh", "-c", "exec loginctl enable-linger \"$SUDO_USER\""]
        )
    }

    /// Where the profile of ``bwrapProfile`` goes.
    package static let bwrapProfilePath = "/etc/apparmor.d/drakkar-bwrap"

    /// Writes and loads an AppArmor profile that lets `bwrap` make user namespaces, which Ubuntu 23.10 and later
    /// allow only to programs with a profile; everything else stays restricted.
    ///
    /// The server finds `bwrap` itself: no word of the check goes into the command. The script has no backslash,
    /// which fish reads inside the quotes the line goes in.
    package static var bwrapProfile: FixCommand {
        FixCommand(
            ["apparmor_parser", "-r", bwrapProfilePath],
            runs: ["/bin/sh", "-c", bwrapProfileScript],
            shown: "echo 'profile drakkar-bwrap /usr/bin/bwrap flags=(unconfined) { userns, }' | sudo tee "
                + "\(bwrapProfilePath) && sudo apparmor_parser -r \(bwrapProfilePath)"
        )
    }

    /// The script of ``bwrapProfile``, which ends with loading the profile.
    package static var bwrapProfileScript: String {
        let lines = [
            "abi <abi/4.0>,", "include <tunables/global>",
            "profile drakkar-bwrap \"'\"$b\"'\" flags=(unconfined) {", "  userns,",
            "  include if exists <local/drakkar-bwrap>", "}",
        ]
        let echoes = lines.map { "echo '\($0)'" }.joined(separator: "; ")
        return "b=$(command -v bwrap) && { \(echoes); } > \(bwrapProfilePath) && apparmor_parser -r \(bwrapProfilePath)"
    }

    /// What lets automations with commands run in Claude Code's sandbox: the missing packages, then the profile
    /// AppArmor needs for `bwrap`, in one command; `nil` when nothing here helps, as when the system's settings turn
    /// user namespaces off, or the C library is unknown and packages are missing.
    package static func sandbox(_ sandbox: SandboxCheck, on library: ServerCheck.CLibrary?) -> FixCommand? {
        let packages = sandbox.missingPackages
        let needsProfile = sandbox.userNamespaces == .deniedByAppArmor
        guard !packages.isEmpty else { return needsProfile ? bwrapProfile : nil }
        guard let install = install(packages, on: library) else { return nil }
        guard needsProfile else { return install }
        let adds = library == .musl ? "apk add \"$@\"" : "apt-get update && apt-get install -y \"$@\""
        return FixCommand(
            install.words,
            runs: ["/bin/sh", "-c", adds + " && " + bwrapProfileScript, "sh"] + packages,
            shown: install.shown + " && " + bwrapProfile.shown
        )
    }
}

/// Why the commands of automations can't run in Claude Code's sandbox on a machine, as Requirements and Settings ›
/// Machines say it: the first cause, in the order fixes go — missing packages, AppArmor, user namespaces turned off,
/// bubblewrap that fails.
package enum SandboxWords {
    /// The cause after `Sandbox for commands: `; `nil` when the sandbox starts.
    package static func reason(_ sandbox: SandboxCheck) -> String? {
        switch (sandbox.bwrap, sandbox.socat) {
        case (false, false): return "bubblewrap and socat are missing"
        case (false, true): return "bubblewrap is missing"
        case (true, false): return "socat is missing"
        case (true, true): break
        }
        switch sandbox.userNamespaces {
        case .allowed: return nil
        case .deniedByAppArmor: return "AppArmor blocks bubblewrap"
        case .deniedBySysctl: return "user namespaces are off"
        case .denied: return "bubblewrap can't start here"
        }
    }

    /// True when a command fixes it: what is missing is packages and AppArmor's profile.
    package static func isFixable(_ sandbox: SandboxCheck) -> Bool {
        !sandbox.missingPackages.isEmpty || sandbox.userNamespaces == .deniedByAppArmor
    }

    /// What Requirements says of it after `Sandbox for commands.`.
    package static func why(_ sandbox: SandboxCheck) -> String {
        switch sandbox.userNamespaces {
        case .deniedBySysctl where sandbox.missingPackages.isEmpty:
            return "Turned off by the server's owner (sysctl). Agents' commands can't run in a sandbox there."
        case .denied where sandbox.missingPackages.isEmpty:
            return "bubblewrap fails on the server for a reason its settings don't show, such as a container's "
                + "limits. Agents' commands can't run in a sandbox there."
        default: break
        }
        let profile = sandbox.userNamespaces == .deniedByAppArmor
        let parts = [sandbox.bwrap ? nil : "bubblewrap", sandbox.socat ? nil : "socat", profile ? "profile" : nil]
        let needs = parts.compactMap(\.self).count
        var text = "Automations run their commands in bubblewrap"
        switch (sandbox.socat, profile) {
        case (false, true):
            text +=
                "; socat gives the sandbox its network, and Ubuntu lets bubblewrap make namespaces only with an "
                + "AppArmor profile."
        case (false, false): text += "; socat gives the sandbox its network."
        case (true, true):
            text += ". Ubuntu lets it make namespaces only with an AppArmor profile; this one is for bwrap alone."
        case (true, false): text += "."
        }
        return text + " Without \(needs > 1 ? "them" : "it") \(stopped(by: sandbox)) don't start; tabs work."
    }

    private static func stopped(by sandbox: SandboxCheck) -> String {
        let commands = "automations with commands"
        let alwaysSandboxed = AgentDefinitions.known.all.filter { $0.bringsSandbox && $0.abilities.contains(.servers) }
        guard sandbox.userNamespaces != .allowed, !alwaysSandboxed.isEmpty else { return commands }
        let names = alwaysSandboxed.map(\.displayName).joined(separator: ", ")
        return "\(commands) and any automation or Ask of \(names)"
    }

    /// What Settings › Machines says under the cause.
    package static func note(_ sandbox: SandboxCheck) -> String {
        let stopped = stopped(by: sandbox)
        let note = "\(stopped.prefix(1).uppercased())\(stopped.dropFirst()) don't start on the server; tabs work."
        guard sandbox.missingPackages.isEmpty else { return note }
        switch sandbox.userNamespaces {
        case .deniedBySysctl, .denied: return why(sandbox)
        case .allowed, .deniedByAppArmor: return note
        }
    }
}

/// The lines of the setup's Requirements from the first look at a server, each lacking one with its fix.
package struct ServerRequirements: Sendable {
    package let check: ServerCheck
    /// The server's name, as the lines name it.
    package let machine: String
    package let agents: [AgentKind]

    package init(_ check: ServerCheck, machine: String = "the server", agents: [AgentKind]) {
        self.agents = agents
        self.check = check
        self.machine = machine
    }

    /// The lines: what the server has first, then what it lacks.
    package var lines: [ServerRequirement] {
        var lines = [system, disk, memory, tools]
        lines += [home, hostFolder, installTools, ssh, git, certificates, linger, sandbox].compactMap(\.self)
        return lines
    }

    /// The command that fixes the line of `kind`, `nil` when nothing does.
    package func fix(_ kind: ServerRequirement.Kind) -> FixCommand? {
        let library = check.cLibrary
        switch kind {
        case .tools: return FixCommand.install(missingPackages, on: library)
        case .installTools:
            return FixCommand.install(["gzip", "coreutils"], on: library)
        case .ssh: return FixCommand.install(["openssh-client"], on: library)
        case .git: return FixCommand.install(["git"], on: library)
        case .certificates: return FixCommand.install(["ca-certificates"], on: library)
        case .sandbox: return FixCommand.sandbox(check.sandbox, on: library)
        case .linger: return FixCommand.linger(shownAs: check.user.isEmpty ? "$USER" : check.user)
        case .system, .disk, .memory, .home, .hostFolder: return nil
        }
    }

    /// `deploy@dev-4.example.net · Ubuntu 24.04.1 LTS · x86_64`.
    package func subtitle(address: String) -> String {
        [address, check.systemName.isEmpty ? nil : check.systemName, check.architecture]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: - Lines

    private var system: ServerRequirement {
        guard check.problems.contains(.unsupportedSystem) else {
            return ServerRequirement(.system, .met, title: "Linux \(check.architecture)", detail: check.systemName)
        }
        let system = "\(check.os) \(check.architecture)".trimmingCharacters(in: .whitespaces)
        return ServerRequirement(
            .system,
            .blocking,
            title: "\(system) — drakkar-host runs on Linux x86_64 and aarch64",
            detail: check.systemName
        )
    }

    private var disk: ServerRequirement {
        let free = check.diskFreeBytes.map(Self.size)
        guard check.problems.contains(.notEnoughDisk) else {
            return ServerRequirement(.disk, .met, title: "Disk space in ~", detail: free.map { "\($0) free" } ?? "")
        }
        return ServerRequirement(
            .disk,
            .warning,
            title: "Disk space in ~: \(free ?? "") — Drakkar needs \(Self.size(ServerCheck.minimumDiskBytes))",
            detail: free.map { "\($0) free" } ?? ""
        )
    }

    private var memory: ServerRequirement {
        let memory = check.memoryBytes.map(Self.size)
        guard check.problems.contains(.tooLittleMemory) else {
            return ServerRequirement(.memory, .met, title: "Memory", detail: memory ?? "")
        }
        return ServerRequirement(
            .memory,
            .warning,
            title:
                "Memory: \(memory ?? "") — \(agents.productNames) \(agents.count > 1 ? "need" : "needs") \(Self.size(ServerCheck.minimumMemoryBytes))",
            detail: memory ?? "",
            why: ("Memory.", "\(agents.productNames) may stop on a server with less.")
        )
    }

    private var lacking: [AgentKind] { agents.filter { !missingTools(of: $0).isEmpty } }

    private func missingTools(of agent: AgentKind) -> [String] {
        guard let setup = agent.serverSetup else { return [] }
        let isMusl = check.cLibrary == .musl
        let missing = (isMusl ? setup.muslTools : setup.tools).filter { check.tools[$0] == nil }
            .map { $0 == "rg" ? "ripgrep" : $0 }
        return missing.isEmpty ? [] : missing + (isMusl ? setup.muslPackages : [])
    }

    private var missingPackages: [String] {
        var seen = Set<String>()
        return agents.flatMap(missingTools(of:)).filter { seen.insert($0).inserted }
    }

    private var tools: ServerRequirement {
        let found = ["git", "bash", "curl"].filter { check.tools[$0] != nil }
        let missing = missingPackages
        guard !missing.isEmpty else {
            return ServerRequirement(.tools, .met, title: found.isEmpty ? "Tools" : found.joined(separator: ", "))
        }
        return ServerRequirement(
            .tools,
            .warning,
            title: "\(lacking.productNames) \(lacking.count > 1 ? "need" : "needs") \(missing.joined(separator: ", "))",
            detail: "\(lacking.productNames) \(lacking.count > 1 ? "don't" : "doesn't") install",
            why: (lacking.productNames, toolsReason),
            command: fix(.tools)?.shown,
            fixedTitle: "\(lacking.productNames) \(lacking.count > 1 ? "have what they need" : "has what it needs")"
        )
    }

    private var toolsReason: String {
        let installs = lacking.count > 1 ? "install" : "installs"
        guard check.cLibrary == .musl else {
            return "\(installs) with curl, and \(missingPackages.joined(separator: ", ")) "
                + "must be there."
        }
        return lacking.contains { !($0.serverSetup?.muslPackages ?? []).isEmpty }
            ? "\(installs) with curl; on Alpine it also needs bash, ripgrep and the C++ runtime."
            : "\(installs) with curl, and its tabs run with bash."
    }

    private var home: ServerRequirement? {
        guard check.problems.contains(.noHome) else { return nil }
        return ServerRequirement(
            .home,
            .blocking,
            title: "No home folder",
            detail: check.home.isEmpty ? "HOME is empty" : check.home
        )
    }

    private var hostFolder: ServerRequirement? {
        guard check.problems.contains(.hostFolderUnwritable), !check.problems.contains(.noHome) else { return nil }
        return ServerRequirement(
            .hostFolder,
            .blocking,
            title: "~/.drakkar-host can't be written",
            detail: check.hostFolder
        )
    }

    private var installTools: ServerRequirement? {
        guard check.problems.contains(.noInstallTools) else { return nil }
        let missing = ["gzip", "sha256sum"].filter { check.tools[$0] == nil }
        return ServerRequirement(
            .installTools,
            .blocking,
            title: "\(missing.joined(separator: " and ")) \(missing.count == 1 ? "is" : "are") missing",
            detail: "the install runs them",
            command: fix(.installTools)?.shown,
            fixedTitle: "gzip and sha256sum are there"
        )
    }

    private var ssh: ServerRequirement? {
        guard check.problems.contains(.noSSH) else { return nil }
        return ServerRequirement(
            .ssh,
            .warning,
            title: "ssh is missing",
            detail: "git over ssh",
            why: ("ssh.", "git reaches origins at git@… addresses with it; without it only https works."),
            command: fix(.ssh)?.shown,
            fixedTitle: "ssh is there"
        )
    }

    private var git: ServerRequirement? {
        guard check.problems.contains(.noGit) else { return nil }
        return ServerRequirement(
            .git,
            .warning,
            title: "git is missing",
            detail: "projects need it",
            why: ("git.", "Projects go onto the server as clones, and agents commit and push with it."),
            command: fix(.git)?.shown,
            fixedTitle: "git is there"
        )
    }

    private var certificates: ServerRequirement? {
        guard check.problems.contains(.noRootCertificates) else { return nil }
        return ServerRequirement(
            .certificates,
            .warning,
            title: "Root certificates are missing",
            detail: "https doesn't work",
            why: (
                "Root certificates.",
                "The server checks with them who it talks to; without them git over https, downloads and Drakkar's own "
                    + "connections fail."
            ),
            command: fix(.certificates)?.shown,
            fixedTitle: "Root certificates are there"
        )
    }

    private var linger: ServerRequirement? {
        guard check.problems.contains(.noLinger) else { return nil }
        return ServerRequirement(
            .linger,
            .warning,
            title: "Linger is off",
            detail: "agents stop when you log out",
            why: ("Linger.", "Without it, systemd stops drakkar-host and its agents when you log out of the server."),
            command: fix(.linger)?.shown,
            fixedTitle: "Linger is on"
        )
    }

    /// One line for every cause: the first one after the colon, and one command that fixes all it can.
    private var sandbox: ServerRequirement? {
        guard let reason = SandboxWords.reason(check.sandbox) else { return nil }
        return ServerRequirement(
            .sandbox,
            .warning,
            title: "Sandbox for commands: \(reason)",
            detail: "automations with commands",
            why: ("Sandbox for commands.", SandboxWords.why(check.sandbox)),
            command: fix(.sandbox)?.shown,
            fixedTitle: "Sandbox for commands works"
        )
    }

    /// `41 GB`, `512 MB`: in units of 1024, as `df -h` and `free -h` on the server count them.
    nonisolated static func size(_ bytes: UInt64) -> String {
        HostInstallFailure.size(bytes)
    }
}
