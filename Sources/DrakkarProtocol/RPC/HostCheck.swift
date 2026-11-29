/// What `host.check` finds on the host's machine now: what the automations of the machine need from it, and what
/// Settings › Machines tells of the machine.
package struct HostCheck: Codable, Hashable, Sendable {
    /// Whether the commands of automations can run, `nil` on a machine whose sandbox needs nothing it may lack, as
    /// a Mac.
    package var sandbox: SandboxCheck?
    /// The machine's system, its clock and how the host is kept there; `nil` from a host that does not tell.
    package var machine: HostMachine?
    /// When this host started; `nil` from a host that does not tell.
    package var startedAt: Timestamp?

    package init(sandbox: SandboxCheck?, machine: HostMachine? = nil, startedAt: Timestamp? = nil) {
        self.sandbox = sandbox
        self.machine = machine
        self.startedAt = startedAt
    }
}

/// The machine a host runs on, as Settings › Machines and the automations' When tell it.
package struct HostMachine: Codable, Hashable, Sendable {
    /// The system's own name, such as `PRETTY_NAME` of `/etc/os-release` (`Ubuntu 24.04.1 LTS`) or `macOS 27`; `nil`
    /// when the machine does not tell.
    package var system: String?
    /// Whether systemd runs the system, so a user unit keeps the host after logout; `nil` on a Mac, where launchd does.
    package var systemd: Bool?
    /// The name of the machine's own time zone, such as `Etc/UTC` or `Europe/Berlin`; `nil` when it does not tell.
    package var timeZone: String?
    /// What the machine is, such as `MacBook Pro`; `nil` when it does not tell, as a server.
    package var model: String?
    /// How many other machines share its home, over NFS say: Remove machine then deletes only this machine's part of
    /// the host's folder; `nil` where the host does not look, as on a Mac.
    package var homeSharedWith: Int?

    package init(
        system: String? = nil,
        systemd: Bool? = nil,
        timeZone: String? = nil,
        model: String? = nil,
        homeSharedWith: Int? = nil
    ) {
        self.system = system
        self.systemd = systemd
        self.timeZone = timeZone
        self.model = model
        self.homeSharedWith = homeSharedWith
    }
}

extension RPCMethod where Params == Empty, Result == HostCheck {
    /// Looks at the host's machine: whether its automations' commands can run there.
    package static var hostCheck: Self { Self("host.check", changesState: false) }
}

/// Whether Claude Code's sandbox starts on a Linux machine: an automation's commands run only inside it.
///
/// It is bubblewrap (`bwrap`) with `socat` for the sandbox's network, and bubblewrap needs a user namespace of an
/// unprivileged user: Ubuntu 23.10 and later restrict them with AppArmor, some systems turn them off.
package struct SandboxCheck: Codable, Hashable, Sendable {
    /// Whether the machine lets bubblewrap make a user namespace.
    package enum UserNamespaces: String, Codable, Hashable, Sendable {
        case allowed
        /// `kernel.apparmor_restrict_unprivileged_userns` is on and no AppArmor profile lets `bwrap` make one.
        case deniedByAppArmor
        /// `user.max_user_namespaces` is 0, or Debian's `kernel.unprivileged_userns_clone` is.
        case deniedBySysctl
        /// `bwrap` failed for a reason the system's settings do not show, such as a container's seccomp.
        case denied
    }

    /// The system settings that decide about user namespaces, each as `/proc/sys` holds it; `nil` where the system
    /// has no such setting.
    package struct Settings: Hashable, Sendable {
        /// `/proc/sys/kernel/apparmor_restrict_unprivileged_userns`.
        package var appArmorRestricts: String?
        /// `/proc/sys/kernel/unprivileged_userns_clone`, Debian's own.
        package var unprivilegedClone: String?
        /// `/proc/sys/user/max_user_namespaces`.
        package var maxUserNamespaces: String?

        package init(
            appArmorRestricts: String? = nil,
            unprivilegedClone: String? = nil,
            maxUserNamespaces: String? = nil
        ) {
            self.appArmorRestricts = appArmorRestricts
            self.unprivilegedClone = unprivilegedClone
            self.maxUserNamespaces = maxUserNamespaces
        }

        /// The files of the settings under `/proc/sys`.
        package static let files = [
            "kernel/apparmor_restrict_unprivileged_userns", "kernel/unprivileged_userns_clone",
            "user/max_user_namespaces",
        ]

        /// Takes the value of the setting at `file`, one of ``files``.
        package mutating func set(_ file: some StringProtocol, to value: String) {
            let trimmed = value.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            switch file {
            case "kernel/apparmor_restrict_unprivileged_userns": appArmorRestricts = trimmed
            case "kernel/unprivileged_userns_clone": unprivilegedClone = trimmed
            case "user/max_user_namespaces": maxUserNamespaces = trimmed
            default: break
            }
        }
    }

    /// The arguments of the try that tells whether bubblewrap starts: every namespace, as the sandbox makes them.
    package static let probeArguments = ["--unshare-all", "--ro-bind", "/", "/", "true"]

    /// Whether `bwrap` is on the `PATH`.
    package var bwrap: Bool
    /// Whether `socat` is on the `PATH`: the sandbox does not start without it.
    package var socat: Bool
    package var userNamespaces: UserNamespaces

    package init(bwrap: Bool, socat: Bool, userNamespaces: UserNamespaces) {
        self.bwrap = bwrap
        self.socat = socat
        self.userNamespaces = userNamespaces
    }

    /// Reads what the machine shows.
    ///
    /// - Parameters:
    ///   - bwrap: Whether `bwrap` is on the `PATH`.
    ///   - socat: Whether `socat` is.
    ///   - bwrapRan: Whether the try with ``probeArguments`` exited with 0; `nil` without `bwrap`.
    ///   - settings: The system's settings.
    package init(bwrap: Bool, socat: Bool, bwrapRan: Bool?, settings: Settings) {
        self.init(
            bwrap: bwrap,
            socat: socat,
            userNamespaces: Self.userNamespaces(bwrapRan: bwrapRan, settings: settings)
        )
    }

    /// True when an automation's commands can run.
    package var isReady: Bool {
        bwrap && socat && userNamespaces == .allowed
    }

    /// The packages that are missing, by their names in apt and apk.
    package var missingPackages: [String] {
        (bwrap ? [] : ["bubblewrap"]) + (socat ? [] : ["socat"])
    }

    /// Whether bubblewrap may make a user namespace.
    ///
    /// The try decides when it ran: a profile that allows `bwrap` leaves the AppArmor setting on. Without one, the
    /// settings tell what would stop it.
    ///
    /// - Parameters:
    ///   - bwrapRan: Whether the try exited with 0; `nil` when it did not run.
    ///   - settings: The system's settings.
    /// - Returns: What stops it, or that nothing does.
    package static func userNamespaces(bwrapRan: Bool?, settings: Settings) -> UserNamespaces {
        if bwrapRan == true { return .allowed }
        if settings.maxUserNamespaces == "0" || settings.unprivilegedClone == "0" { return .deniedBySysctl }
        if settings.appArmorRestricts == "1" { return .deniedByAppArmor }
        return bwrapRan == false ? .denied : .allowed
    }
}
