/// The systemd user unit that keeps the daemon: a template, `drakkar-host@.service`, whose instance is a build.
///
/// Each build's daemon is an instance of its own, `drakkar-host@<build>.service`: a new build's daemon starts
/// beside the old one and takes over from it by `host.handover`, without stopping it from systemd.
enum SystemdUnit {
    static let templateName = "drakkar-host@.service"

    /// The template, for the host's folder at `hostFolder`.
    ///
    /// - Returns: The unit file's text; `nil` for a folder whose path a unit file cannot hold, a line break in it.
    static func template(hostFolder: String) -> String? {
        guard !hostFolder.utf8.contains(where: { $0 == 10 || $0 == 13 }) else { return nil }
        return """
            # Written by drakkar-host: the daemon of the Drakkar host, one instance a build (%I).
            [Unit]
            Description=Drakkar host %I

            [Service]
            # --replace: the unit's daemon takes over from one of its build started outside the unit.
            ExecStart="\(quoted(hostFolder))/bin/%I/drakkar-host" daemon --replace
            # The daemon gets SIGTERM, what it left running SIGKILL: sessions run in scopes of their own, out of
            # this cgroup.
            KillMode=mixed
            Restart=on-failure
            RestartSec=2

            [Install]
            WantedBy=default.target

            """
    }

    /// The instance of `build`.
    static func instance(_ build: String) -> String {
        "drakkar-host@\(escaped(build)).service"
    }

    /// Whether `name` is an instance of the template, of any build.
    static func isInstance(_ name: String) -> Bool {
        name.hasPrefix("drakkar-host@") && name.hasSuffix(".service") && name != templateName
    }

    /// `build` as an instance name: a build's characters are letters, digits and `. _ + -`; a unit name cannot hold
    /// `+`, and `%I` reads `-` as `/`. `%I` turns `\x2b` and `\x2d` back into them.
    static func escaped(_ build: String) -> String {
        build.replacing("-", with: "\\x2d").replacing("+", with: "\\x2b")
    }

    /// A path inside a double-quoted argument of `ExecStart`: systemd reads `%` as a specifier and `$` as a
    /// variable there, and `\` and `"` as escapes.
    static func quoted(_ path: String) -> String {
        var text = ""
        for character in path {
            switch character {
            case "%": text += "%%"
            case "$": text += "$$"
            case "\\": text += "\\\\"
            case "\"": text += "\\\""
            default: text.append(character)
            }
        }
        return text
    }
}
