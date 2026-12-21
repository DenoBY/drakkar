import DrakkarModel

/// The commands Settings › Machines runs on a server over its ssh, beside the host's own connection: the removal of
/// the host's folder; Restart host is `RemoteCommand.hostRestart(build:)`.
package enum HostCommands {
    /// The line the removal prints once the folder, or this server's part of it, is gone.
    package static let removedLine = "drakkar-remove done"
    /// The line the removal prints when something still runs from the folder, which then stays.
    package static let busyLine = "drakkar-remove busy"
    /// The line the removal prints when the server's own key is not known and the folder holds any machine's part,
    /// which may be another server's: the folder then stays whole.
    package static let sharedLine = "drakkar-remove shared"

    /// Deletes Drakkar's files on the server once nothing runs from `~/.drakkar-host` any more; for a host stopped
    /// just before, whose processes end a moment after its answer.
    ///
    /// A home no other server shares loses the whole folder and the systemd user unit the host wrote. On a home other
    /// servers share, by their folders in `machines/` or their marks of the last day, only this server's part goes:
    /// `machines/<key>/` and its marks; the agents' sign-in, secrets, session index, binaries and the unit, enabled as
    /// it was, stay theirs. The key is the one `drakkar-host machine-key` of `build` prints, as the host counts the
    /// others (`HostFolder.otherMachineKeys`); without it, a folder that holds any machine's part stays whole.
    ///
    /// - Parameters:
    ///   - build: The Mac's build, whose binary on the server tells the server's key.
    ///   - wait: How many seconds it waits for the processes to end.
    /// - Returns: The command; it prints ``removedLine`` once the files are gone, ``busyLine`` or ``sharedLine`` when
    ///   they stay.
    /// - Throws: `RemoteCommandError` for a build that is not a plain version string.
    package static func removeFolder(build: String, waiting wait: Int = 15) throws(RemoteCommandError)
        -> RemoteCommand
    {
        guard HostBuildName.isValid(build) else { throw RemoteCommandError(build: build) }
        return RemoteCommand(["/bin/sh", "-c", RemoteCommand.oneLine(removeScript), "sh", String(wait), build])
    }

    private static let markFolders = HostMarks.folders.map { #""$root/\#($0)""# }.joined(separator: " ")
    private static let ownMarks = HostMarks.folders.map { #""$root"/\#($0)/*@"$key""# }.joined(separator: " ")

    // As `HostInstaller.installScript`: one line through any login shell, no backslash or single quote. A process runs
    // from the folder when its program is there: the daemon, a session, an automation's run, Drakkar's Claude Code.
    // `others` counts the keys of other machines; without the server's own key it counts that one too, so a server
    // whose key is not known deletes nothing of a folder that holds any machine's part.
    static let removeScript = """
        n=$1 build=$2 root=$HOME/.drakkar-host
        busy() { for p in /proc/[0-9]*; do case $(readlink "$p/exe" 2>/dev/null) in "$root"/*) return 0 ;; esac; done; return 1; }
        i=0
        while busy; do i=$((i + 1)); if [ "$i" -gt "$n" ]; then echo "\(busyLine)"; exit 3; fi; sleep 1; done
        key=$("$root/bin/$build/drakkar-host" machine-key 2>/dev/null)
        case $key in *[/.]*) key= ;; esac
        keys() { ls "$root/machines" 2>/dev/null; find \(markFolders) -type f -name "*@?*" -mmin -1440 2>/dev/null | sed "s/.*@//"; }
        others=$(keys | sort -u | grep -v -x -F -e "$key" | grep -c .)
        if [ -n "$key" ] && [ "$others" -gt 0 ]; then rm -rf "$root/machines/$key" || exit 3; rm -f \(ownMarks); echo "\(removedLine)"; exit 0; fi
        if [ -z "$key" ] && [ "$others" -gt 0 ]; then echo "\(sharedLine)"; exit 3; fi
        rm -rf "$root" || exit 3
        u=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
        rm -f "$u/drakkar-host@.service" "$u"/default.target.wants/drakkar-host@*.service
        if command -v systemctl >/dev/null 2>&1; then systemctl --user daemon-reload >/dev/null 2>&1; fi
        echo "\(removedLine)"
        """
}
