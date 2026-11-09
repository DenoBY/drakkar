import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The folders of Claude Code the host reads its sessions from: `~/.claude`, or the folder of its config.
package struct ClaudeFolders: Sendable, Hashable {
    /// Claude Code's own folder.
    package var root: URL

    /// Reads Claude Code's folder at `root`.
    package init(root: URL) {
        self.root = root
    }

    /// The folder Claude Code uses with `environment`: `CLAUDE_CONFIG_DIR`, `~/` in it meaning `home`, else
    /// `.claude` in `home`.
    package init(environment: [String: String], home: String) {
        let configured = environment["CLAUDE_CONFIG_DIR"].map { path in
            path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
        }
        if let configured, configured.hasPrefix("/") {
            root = URL(filePath: configured, directoryHint: .isDirectory)
        } else {
            root = URL(filePath: home, directoryHint: .isDirectory).appending(
                path: ".claude",
                directoryHint: .isDirectory
            )
        }
    }

    /// Claude Code's user settings, which this only reads.
    var settings: URL {
        root.appending(path: "settings.json", directoryHint: .notDirectory)
    }

    /// Folder with one subfolder of session transcripts per working directory.
    var projects: URL {
        root.appending(path: "projects", directoryHint: .isDirectory)
    }

    /// Registry of running Claude Code processes, one `<pid>.json` each.
    var sessions: URL {
        root.appending(path: "sessions", directoryHint: .isDirectory)
    }

    /// Transcript folders of sessions that ran in `directory`.
    ///
    /// Claude Code names the folder after the real path of its working directory (`/private/tmp`, not
    /// `/tmp`), while Drakkar may hold a path through a symlink; both spellings are returned.
    func projectFolders(for directory: URL) -> [URL] {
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
    /// `<root>/.worktrees` gives `<encoded root>--worktrees-`, which every workspace folder name starts
    /// with, also once the workspace is removed. Both spellings of the path are returned, as in
    /// ``projectFolders(for:)``; the folder itself may be gone, so its parent is resolved.
    func projectFolderPrefixes(inside folder: URL) -> [String] {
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
        let real = joined(realPath(of: folder.deletingLastPathComponent()), folder.lastPathComponent)
        return real == plain ? [real] : [real, plain]
    }

    /// The path without a trailing slash, as git and the agents record a working directory.
    static func plainPath(of directory: URL) -> String {
        let path = directory.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The path with symlinks resolved by `realpath(3)`.
    ///
    /// A path that does not exist, such as a session's working directory deleted since, resolves through the
    /// nearest folder above it that does, so both spellings of it still compare equal.
    static func realPath(of directory: URL) -> String {
        realPath(plainPath(of: directory))
    }

    private static func realPath(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard let slash = path.lastIndex(of: "/") else { return path }
        let parent = slash == path.startIndex ? "/" : String(path[..<slash])
        guard parent != path else { return path }
        return joined(realPath(parent), String(path[path.index(after: slash)...]))
    }

    /// `folder` and `name` joined by one slash.
    private static func joined(_ folder: String, _ name: String) -> String {
        guard !name.isEmpty else { return folder }
        return folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }
}
