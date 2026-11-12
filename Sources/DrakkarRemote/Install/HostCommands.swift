/// The commands Settings › Machines runs on a server over its ssh, beside the host's own connection: the removal of
/// the host's folder; Restart host is `RemoteCommand.hostRestart(build:)`.
package enum HostCommands {
    /// The line the removal prints once the folder is gone.
    package static let removedLine = "drakkar-remove done"
    /// The line the removal prints when something still runs from the folder, which then stays.
    package static let busyLine = "drakkar-remove busy"

    /// Deletes `~/.drakkar-host` once nothing runs from it any more, and the systemd user unit the host wrote; for a
    /// host stopped just before, whose processes end a moment after its answer.
    ///
    /// - Parameter wait: How many seconds it waits for them to end.
    /// - Returns: The command; it prints ``removedLine`` once the folder is gone, ``busyLine`` when it stays.
    package static func removeFolder(waiting wait: Int = 15) -> RemoteCommand {
        RemoteCommand(["/bin/sh", "-c", RemoteCommand.oneLine(removeScript), "sh", String(wait)])
    }

    // As `HostInstaller.installScript`: one line through any login shell, no backslash. A process runs from the folder
    // when its program is there: the daemon, a session, an automation's run, Drakkar's Claude Code.
    static let removeScript = """
        n=$1 root=$HOME/.drakkar-host
        busy() { for p in /proc/[0-9]*; do case $(readlink "$p/exe" 2>/dev/null) in "$root"/*) return 0 ;; esac; done; return 1; }
        i=0
        while busy; do i=$((i + 1)); if [ "$i" -gt "$n" ]; then echo "\(busyLine)"; exit 3; fi; sleep 1; done
        rm -rf "$root" || exit 3
        u=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
        rm -f "$u/drakkar-host@.service" "$u"/default.target.wants/drakkar-host@*.service
        if command -v systemctl >/dev/null 2>&1; then systemctl --user daemon-reload >/dev/null 2>&1; fi
        echo "\(removedLine)"
        """
}
