import DrakkarModel
import Foundation

/// Which host the folder `~/.drakkar-host` on a server belongs to: the id its daemon answers with, read before
/// anything is installed there.
///
/// The daemon keeps its id in `state/host-id` with the machine it was made on, `/etc/machine-id`, and makes a new one
/// when there is no file or the file is another machine's (`HostFolder.hostID()`): this reads it the same way.
package enum InstalledHost: Sendable, Hashable {
    /// No host was there yet, or its id was made on another machine: the next host to start makes a new one.
    case newID
    /// The host whose daemon answers with this id.
    case host(HostID)
    /// The file holds no id the daemon takes, or cannot be read.
    case unreadable

    // MARK: - On the server

    /// The first line of the facts: what the user's shell startup files print comes before it.
    static let marker = "drakkar-host-id 1"

    /// The command that prints the kept id and the machine's ids, `key=value` lines after ``marker``; nothing after it
    /// without a kept id.
    static let command = RemoteCommand(["/bin/sh", "-c", RemoteCommand.oneLine(script)])

    // As `HostInstaller.installScript`: one line through any login shell, no backslash. The daemon replaces the file by
    // a rename: one read takes both lines of the same file. A link, not a file, or another user's file the daemon
    // refuses as it does (`readOwnFile`): `id=` alone reads as unreadable.
    static let script = """
        f=$HOME/.drakkar-host/state/host-id
        echo "\(marker)"
        [ -e "$f" ] || [ -L "$f" ] || exit 0
        [ -L "$f" ] && { echo "id="; exit 0; }
        [ -f "$f" ] && [ -O "$f" ] || { echo "id="; exit 0; }
        i= k=
        { IFS= read -r i; IFS= read -r k; } <"$f"
        echo "id=$i"
        echo "kept=$k"
        echo "etc=$(cat /etc/machine-id 2>/dev/null)"
        echo "dbus=$(cat /var/lib/dbus/machine-id 2>/dev/null)"
        exit 0
        """

    /// Reads what the command printed; `nil` without the marker, as when the command did not run.
    ///
    /// - Parameter output: Its stdout.
    init?(parsing output: String) {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let start = lines.lastIndex(where: { $0 == Self.marker }) else { return nil }
        var facts: [Substring: String] = [:]
        for line in lines[lines.index(after: start)...] {
            guard let equals = line.firstIndex(of: "=") else { continue }
            facts[line[..<equals]] = String(line[line.index(after: equals)...])
        }
        guard let id = facts["id"] else {
            self = .newID
            return
        }
        // As the daemon takes it: a lowercase UUID.
        guard id.utf8.count == 36, id == id.lowercased(), UUID(uuidString: id) != nil else {
            self = .unreadable
            return
        }
        // The daemon's machine: the first of the two files that names one, trimmed as the daemon trims it.
        let trimmed = { (key: Substring) in (facts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let machine = [trimmed("etc"), trimmed("dbus")].first { !$0.isEmpty } ?? ""
        self = trimmed("kept") == machine ? .host(HostID(rawValue: id)) : .newID
    }
}
