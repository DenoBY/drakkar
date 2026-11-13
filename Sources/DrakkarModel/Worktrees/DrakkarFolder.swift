/// The repository's `.drakkar/workspace/` folder: scripts that setup and teardown call, next to `workspace.json`.
///
/// Only this folder goes to workspaces; the rest of `.drakkar/` is neither read nor changed. Its files are read on
/// their machine; these are the names and the rules both sides share.
package enum DrakkarFolder {
    /// The top-level entry that holds the folder, for what compares the entries of a workspace's folder.
    package static let name = PlainRootCopies.drakkarName
    /// The folder, relative to the repository root.
    package static let workspacePath = WorkspaceConfig.folderPath
    /// The fingerprint of a file that could not be read; no SHA-256 looks like it.
    package static let unreadable = "unreadable"
    /// Where a teardown moves a workspace's own `.drakkar/workspace/` before the approved copy takes its place;
    /// `-2`, `-3`… follow when it is taken.
    package static let keptName = ".drakkar.kept"

    /// Returns true for the folder or a path inside it, relative to the repository root as git prints it, or for
    /// `.drakkar` itself: a link there is what replaces the folder when it goes.
    package static func contains(_ path: String) -> Bool {
        path == name || path == workspacePath || path.hasPrefix(workspacePath + "/")
    }

    /// Returns true for a folder a teardown moved aside, `.drakkar.kept` or `.drakkar.kept-<n>`, or a path inside
    /// one, as git prints it.
    package static func isSetAside(_ path: String) -> Bool {
        guard let first = path.split(separator: "/").first, first.hasPrefix(keptName) else { return false }
        let rest = first.dropFirst(keptName.count)
        guard !rest.isEmpty else { return true }
        let number = rest.dropFirst()
        return rest.first == "-" && !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Why commands with these fingerprints must not run, `nil` when every file was read.
    package static func problem(in fingerprints: [String: String]) -> String? {
        let unread = fingerprints.filter { $0.value == unreadable }.keys.sorted()
        guard let first = unread.first else { return nil }
        return "Drakkar could not read \(first) to check it against what you approved."
    }
}
