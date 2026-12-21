#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Claude Code's own folder as the app and a host both read it: `~/.claude`, or the folder of its config.
package struct ClaudeFolders: Sendable, Hashable {
    package var root: URL

    package init(root: URL) {
        self.root = root
    }

    /// The folder Claude Code uses with `environment`: `CLAUDE_CONFIG_DIR`, `~/` in it meaning `home`, else
    /// `.claude` in `home`.
    package init(environment: [String: String], home: String) {
        root = URL(filePath: ClaudeConfigFolder.path(environment: environment, home: home), directoryHint: .isDirectory)
    }

    /// Returns where Claude Code keeps its own MCP servers: `.claude.json` in `CLAUDE_CONFIG_DIR` when it is set, else
    /// in the home; nothing is read.
    package static func userSettingsFile(environment: [String: String], home: URL) -> URL {
        let folder = ClaudeConfigFolder.configured(environment: environment, home: PathKey.plain(home))
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
        return (folder ?? home).appending(path: ".claude.json", directoryHint: .notDirectory)
    }

    package var settingsFile: URL {
        root.appending(path: "settings.json", directoryHint: .notDirectory)
    }

    /// Folder with one subfolder of session transcripts per working directory.
    package var projects: URL {
        root.appending(path: "projects", directoryHint: .isDirectory)
    }

    /// Registry of running Claude Code processes, one `<pid>.json` each.
    package var sessions: URL {
        root.appending(path: "sessions", directoryHint: .isDirectory)
    }

    /// Transcript folders of sessions that ran in `directory`.
    ///
    /// Claude Code names the folder after the real path of its working directory (`/private/tmp`, not
    /// `/tmp`), while Drakkar may hold a path through a symlink; both spellings are returned.
    package func projectFolders(for directory: URL) -> [URL] {
        var names: [String] = []
        for path in [PathKey.real(directory), PathKey.plain(directory)] {
            let name = ProjectFolderName.encode(path)
            if !names.contains(name) {
                names.append(name)
            }
        }
        return names.map { projects.appending(path: $0, directoryHint: .isDirectory) }
    }

    /// Name prefixes of the transcript folders of sessions that ran anywhere inside `folder`.
    ///
    /// `<root>/.worktrees` gives `<encoded root>--worktrees-`, which every workspace folder name starts
    /// with, also once the workspace is removed. Both spellings of the path are returned, as in
    /// ``projectFolders(for:)``; the folder itself may be gone, so its parent is resolved.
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
    package static func spellings(ofFolder folder: URL) -> [String] {
        let plain = PathKey.plain(folder)
        let real = PathKey.joined(PathKey.real(folder.deletingLastPathComponent()), folder.lastPathComponent)
        return real == plain ? [real] : [real, plain]
    }
}
