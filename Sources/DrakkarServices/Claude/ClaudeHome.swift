import DrakkarCore
import Foundation

/// Claude Code's own folder: `~/.claude`, or `CLAUDE_CONFIG_DIR` when it is set.
///
/// Drakkar reads it and, by explicit user action only, appends rename records to transcripts.
package struct ClaudeHome: Sendable, Hashable {
    package var root: URL

    package init(root: URL) {
        self.root = root
    }

    /// The folder Claude Code uses with `environment`.
    package init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        if let configured = environment["CLAUDE_CONFIG_DIR"],
            let url = URL(absolutePath: (configured as NSString).expandingTildeInPath, isDirectory: true)
        {
            root = url
        } else {
            root = home.appending(path: ".claude", directoryHint: .isDirectory)
        }
    }

    /// Folder with one subfolder of session transcripts per working directory.
    package var projects: URL {
        root.appending(path: "projects", directoryHint: .isDirectory)
    }

    /// Registry of running Claude Code processes, one `<pid>.json` each.
    package var sessions: URL {
        root.appending(path: "sessions", directoryHint: .isDirectory)
    }

    /// Claude Code's user settings, which Drakkar only reads.
    package var settingsFile: URL {
        root.appending(path: "settings.json", directoryHint: .notDirectory)
    }

    /// The command of the user's own `statusLine`, `nil` when there is none or the file is unreadable.
    ///
    /// The Mine mode of the status line runs it (`StatusLineScript` reads the same key).
    @concurrent
    package func statusLineCommand() async -> String? {
        guard let data = try? Data(contentsOf: settingsFile),
            let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let statusLine = settings["statusLine"] as? [String: Any],
            let command = statusLine["command"] as? String,
            !command.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return command
    }

    /// Transcript folders of sessions that ran in `directory`.
    ///
    /// Claude Code names the folder after the real path of its working directory (`/private/tmp`,
    /// not `/tmp`), while Drakkar may hold a path through a symlink; both spellings are returned.
    package func projectFolders(for directory: URL) -> [URL] {
        var names: [String] = []
        for path in [Self.realPath(of: directory), Self.plainPath(of: directory)] {
            let name = ProjectFolderName.encode(path)
            if !names.contains(name) {
                names.append(name)
            }
        }
        return names.map { projects.appending(path: $0, directoryHint: .isDirectory) }
    }

    /// Name prefixes of the transcript folders of sessions that ran anywhere inside `folder`.
    ///
    /// `<root>/.worktrees` gives `<encoded root>--worktrees-`, which every workspace folder name
    /// starts with, also once the workspace is removed. Both spellings of the path are returned, as
    /// in ``projectFolders(for:)``; the folder itself may be gone, so its parent is resolved.
    package func projectFolderPrefixes(inside folder: URL) -> [String] {
        var prefixes: [String] = []
        for path in Self.spellings(ofFolder: folder) {
            // A name over the limit is cut and gets a hash; folders inside share only the cut part.
            let encoded = ProjectFolderName.encode(path + "/").utf16.prefix(ProjectFolderName.maxLength)
            let prefix = String(decoding: encoded, as: UTF16.self)
            if !prefixes.contains(prefix) {
                prefixes.append(prefix)
            }
        }
        return prefixes
    }

    /// The real path and the path as given of `folder`, without a trailing slash and without repeats.
    ///
    /// The folder may be gone, so its parent is resolved instead.
    static func spellings(ofFolder folder: URL) -> [String] {
        let plain = plainPath(of: folder)
        let real = (realPath(of: folder.deletingLastPathComponent()) as NSString)
            .appendingPathComponent(folder.lastPathComponent)
        return real == plain ? [real] : [real, plain]
    }

    /// The path without a trailing slash, as Claude Code records a working directory.
    static func plainPath(of directory: URL) -> String {
        FilePaths.plainPath(of: directory)
    }

    /// The path with symlinks resolved, as Claude Code names a transcript folder (``FilePaths/realPath(of:)``).
    static func realPath(of directory: URL) -> String {
        FilePaths.realPath(of: directory)
    }
}
