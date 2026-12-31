import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a server's host keeps an agent it installs for its agents, apart from the user's own.
///
/// ```
/// <agent>/versions/<v>/<platform>/  the versions installed, by platform: machines of one HOME may differ
/// <agent>/marks/<v>-<platform>@<machine>  touched while a machine of the HOME runs that version
/// <agent>/config/            the agent's own folder: its sign-in, settings, instructions, sessions
/// <agent>/instructions.json  the user's instructions the client sent, path → SHA-256
/// ```
package struct AgentSetupFolders: Sendable, Hashable {
    package var root: URL
    /// `~/.drakkar-host/secrets`, 0700.
    package var secrets: URL
    /// The user's home on the server, the agents' `HOME`.
    package var home: String
    /// The key of this machine among those sharing the home, as its own folder `machines/<key>/` is named.
    package var machine: String

    package init(root: URL, secrets: URL, home: String, machine: String) {
        self.root = root
        self.secrets = secrets
        self.home = home
        self.machine = machine
    }

    package init(_ name: String, in host: ServerHostFolders) {
        self.init(
            root: host.root.appending(path: name, directoryHint: .isDirectory),
            secrets: host.secrets,
            home: host.home,
            machine: host.machine
        )
    }

    package var config: URL { root.appending(path: "config", directoryHint: .isDirectory) }
    /// `~/.drakkar-host/scratch`, where the Scratch agent starts its new sessions: the name its folder has in the
    /// Mac's data folder.
    package var scratch: URL {
        root.deletingLastPathComponent().appending(path: "scratch", directoryHint: .isDirectory)
    }
    var versions: URL { root.appending(path: "versions", directoryHint: .isDirectory) }
    /// The marks of the versions the machines of the home run.
    var marks: URL { root.appending(path: HostMarks.folder, directoryHint: .isDirectory) }
    func folder(of version: AgentVersion, for platform: String) -> URL {
        versions.appending(path: version.description, directoryHint: .isDirectory)
            .appending(path: platform, directoryHint: .isDirectory)
    }
    var instructionsList: URL { root.appending(path: "instructions.json", directoryHint: .notDirectory) }

    /// The host's own file at `url`, of `versions`: version 1, which it does not state, 0600.
    func stored<Content, Versions: DataFileVersions>(
        _ url: URL,
        versions: Versions.Type,
        coding: VersionedFileCoding = .readable
    ) -> VersionedFile<Content> {
        VersionedFile(url: url, versions: versions, stamp: .implied, mode: 0o600, coding: coding)
    }
}
