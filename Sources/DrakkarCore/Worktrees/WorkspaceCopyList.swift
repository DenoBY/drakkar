import Foundation

/// How a line of the copy list reaches a new workspace or agent copy.
package enum CopyMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// Cloned once when the copy is made; edits stay in the copy.
    case copy
    /// A workspace gets its own copy and brings its edits back on Merge; an agent copy shares its
    /// parent's through a link, or gets a clone where git would see the link.
    case sync

    /// Reads a mode by its name, or by the name it had before: `copied` for ``copy``, `synced` for ``sync``.
    package init?(name: String) {
        switch name {
        case "copy", "copied": self = .copy
        case "sync", "synced": self = .sync
        default: return nil
        }
    }

    /// Decodes a mode by either name (``init(name:)``); it is encoded by the new one.
    ///
    /// - Throws: `DecodingError` when the value is not a mode's name.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let mode = CopyMode(name: name) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a copy mode: \(name)")
        }
        self = mode
    }
}

/// An agent file a project may keep out of git, such as `.claude`: synced without a line of its own until
/// the user changes its mode or removes it.
package struct SyncPreset: Sendable, Hashable {
    /// Relative to the checkout, without slashes around: `CLAUDE.md`, `.claude`.
    package var path: String
    /// The agent that reads it (``AgentFileSet/agent``), such as `claude`.
    package var agent: String
    /// The program that reads it (``AgentFileSet/reader``), such as `Claude Code`.
    package var reader: String
    package var isFolder: Bool

    package init(path: String, agent: String, reader: String, isFolder: Bool) {
        self.path = path
        self.agent = agent
        self.reader = reader
        self.isFolder = isFolder
    }

    /// The roots of every agent's files, in the agents' order.
    package static let all: [SyncPreset] = AgentFileSet.all.flatMap { files in
        files.roots.map {
            SyncPreset(path: $0, agent: files.agent, reader: files.reader, isFolder: files.folders.contains($0))
        }
    }

    /// The path as text shows it: a folder with its `/`, such as `.claude/`.
    package var shownPath: String {
        isFolder ? path + "/" : path
    }

    /// Presets that stand for the rest in a sentence, such as `.claude/ and CLAUDE.md`: each agent's first
    /// folder and first file.
    package static var examples: String {
        let shown = AgentFileSet.all.flatMap { files in
            let presets = all.filter { $0.agent == files.agent }
            return [presets.first(where: \.isFolder), presets.first { !$0.isFolder }].compactMap { $0?.shownPath }
        }
        guard let last = shown.last else { return "" }
        return shown.count == 1 ? last : shown.dropLast().joined(separator: ", ") + " and " + last
    }

    /// The preset a copy-list line names, such as `.claude` for `/.claude/`; `nil` for any other line.
    package static func named(_ line: String) -> SyncPreset? {
        let path = WorkspaceCopyList.normalizedPath(line)
        return all.first { $0.path == path }
    }
}

/// A line of the copy list with its mode.
package struct CopyRow: Sendable, Hashable {
    /// A gitignore pattern for a copied line; a path without slashes around for a synced one.
    package var path: String
    package var mode: CopyMode

    package init(path: String, mode: CopyMode) {
        self.path = path
        self.mode = mode
    }
}

/// The copy list of a project's workspace settings: the copied and the synced lines, and the presets the
/// user removed.
///
/// A preset that is neither a line nor removed is synced all the same (``implicitPresets``), so a project
/// that keeps `CLAUDE.md` out of git syncs it without being set up.
package struct WorkspaceCopyList: Sendable, Hashable {
    /// Gitignore patterns cloned once into each new workspace and agent copy.
    package var copied: [String]
    /// Paths synced, normalized (``normalizedPath(_:)``), in order.
    package var synced: [String]
    /// Presets the user removed, never synced again on their own.
    package var removedPresets: [String]

    /// Makes the list from lines of both modes; synced paths are normalized and repeats dropped, a copied
    /// line that is also synced among them.
    package init(copied: [String], synced: [String], removedPresets: [String] = []) {
        var paths: [String] = []
        for path in synced.map(Self.normalizedPath) where !path.isEmpty && !paths.contains(path) {
            paths.append(path)
        }
        self.synced = paths
        self.copied = copied.filter { !paths.contains(Self.normalizedPath($0)) }
        let rows = Set(copied.map(Self.normalizedPath) + paths)
        var removed: [String] = []
        for path in removedPresets.map(Self.normalizedPath)
        where SyncPreset.named(path) != nil && !rows.contains(path) && !removed.contains(path) {
            removed.append(path)
        }
        self.removedPresets = removed
    }

    /// Makes the list from lines in the given order.
    package init(rows: [CopyRow], removedPresets: [String] = []) {
        self.init(
            copied: rows.filter { $0.mode == .copy }.map(\.path),
            synced: rows.filter { $0.mode == .sync }.map(\.path),
            removedPresets: removedPresets
        )
    }

    /// Reads the list as stored.
    ///
    /// Without a synced list (`sync == nil`) the list was saved before lines had modes: a preset named in
    /// `copy`, such as `CLAUDE.local.md`, was synced then, so it is a synced line now, and none is removed.
    /// A default line inside such a preset (`.claude/settings.local.json` for `.claude/`) stays copied, as
    /// the copy brought it then: the sync never carries it.
    ///
    /// - Parameters:
    ///   - copy: The stored copy list.
    ///   - sync: The stored synced list, `nil` when the store has none.
    ///   - removedPresets: The stored removed presets, `nil` when the store has none.
    package init(stored copy: [String], sync: [String]?, removedPresets: [String]?) {
        guard let sync else {
            let presets = copy.compactMap(SyncPreset.named).map(\.path)
            var copied = copy.filter { SyncPreset.named($0) == nil }
            for line in WorkspaceConfig.defaultCopy
            where !copied.contains(line) && presets.contains(where: { Self.path(line, isIn: $0) }) {
                copied.append(line)
            }
            self.init(copied: copied, synced: presets)
            return
        }
        self.init(copied: copy, synced: sync, removedPresets: removedPresets ?? [])
    }

    /// The lines, the synced first, each in the list's order.
    package var rows: [CopyRow] {
        synced.map { CopyRow(path: $0, mode: .sync) } + copied.map { CopyRow(path: $0, mode: .copy) }
    }

    /// The presets synced without a line: neither a line of either mode nor removed.
    package var implicitPresets: [SyncPreset] {
        let named = Set(copied.map(Self.normalizedPath) + synced + removedPresets)
        return SyncPreset.all.filter { !named.contains($0.path) }
    }

    /// The paths new workspaces and agent copies sync: the synced lines, then the implicit presets.
    ///
    /// Whether one is synced in the end is up to the disk: a path the base lacks, or git does not
    /// ignore, is skipped there.
    package var syncedRoots: [String] {
        synced + implicitPresets.map(\.path)
    }

    /// The list with `copied` and `synced` in place of its lines, as an agent's whole copy list replaces
    /// it: a preset it does not name keeps its line, its mode or its removal.
    package func replacingLines(copied: [String], synced: [String]) -> WorkspaceCopyList {
        let named = Set((copied + synced).map(Self.normalizedPath))
        var keptCopied = copied
        var keptSynced = synced
        for preset in SyncPreset.all where !named.contains(preset.path) {
            if let line = self.copied.first(where: { Self.normalizedPath($0) == preset.path }) {
                keptCopied.append(line)
            } else if self.synced.contains(preset.path) {
                keptSynced.append(preset.path)
            }
        }
        return WorkspaceCopyList(
            copied: keptCopied,
            synced: keptSynced,
            removedPresets: removedPresets.filter { !named.contains($0) }
        )
    }

    /// Returns `path` without a leading `/` and trailing `/`, as synced paths are compared.
    package static func normalizedPath(_ path: String) -> String {
        var trimmed = Substring(path.trimmingCharacters(in: .whitespaces))
        while trimmed.hasPrefix("/") { trimmed = trimmed.dropFirst() }
        while trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        return String(trimmed)
    }

    /// True when `line` names one path, as a synced line must: no glob (`*`, `?`, `[`), no `!`
    /// negation, no `.` or `..` step.
    ///
    /// Git ignoring it is the other condition, which only the disk can tell.
    package static func namesOnePath(_ line: String) -> Bool {
        let path = normalizedPath(line)
        guard !path.isEmpty, !path.hasPrefix("!"), !path.contains(where: { "*?[\\".contains($0) }) else {
            return false
        }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// True when `path`, relative to the checkout, is `root` or lies inside it.
    package static func path(_ path: String, isIn root: String) -> Bool {
        let path = normalizedPath(path)
        return path == root || path.hasPrefix(root + "/")
    }
}
