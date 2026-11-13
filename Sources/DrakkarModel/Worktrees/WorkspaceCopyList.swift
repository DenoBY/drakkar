#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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
///
/// The agents' presets are ``AgentRegistry/presets``.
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

    /// The path as text shows it: a folder with its `/`, such as `.claude/`.
    package var shownPath: String {
        isFolder ? path + "/" : path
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
    /// Every agent's presets (``AgentRegistry/presets``), synced without a line unless named or removed.
    package let presets: [SyncPreset]

    /// Makes the list from lines of both modes; synced paths are normalized and repeats dropped, a copied
    /// line that is also synced among them.
    ///
    /// - Parameters:
    ///   - copied: The copied lines.
    ///   - synced: The synced lines.
    ///   - removedPresets: The presets the user removed; a path no preset has is dropped.
    ///   - presets: Every agent's presets.
    package init(copied: [String], synced: [String], removedPresets: [String] = [], presets: [SyncPreset]) {
        self.presets = presets
        var paths: [String] = []
        for path in synced.map(Self.normalizedPath) where !path.isEmpty && !paths.contains(path) {
            paths.append(path)
        }
        self.synced = paths
        self.copied = copied.filter { !paths.contains(Self.normalizedPath($0)) }
        let rows = Set(copied.map(Self.normalizedPath) + paths)
        var removed: [String] = []
        for path in removedPresets.map(Self.normalizedPath)
        where presets.contains(where: { $0.path == path }) && !rows.contains(path) && !removed.contains(path) {
            removed.append(path)
        }
        self.removedPresets = removed
    }

    /// Makes the list from lines in the given order, with every agent's presets.
    package init(rows: [CopyRow], removedPresets: [String] = [], presets: [SyncPreset]) {
        self.init(
            copied: rows.filter { $0.mode == .copy }.map(\.path),
            synced: rows.filter { $0.mode == .sync }.map(\.path),
            removedPresets: removedPresets,
            presets: presets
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
    ///   - agents: The agents whose files are the presets and whose settings are copied by default.
    package init(stored copy: [String], sync: [String]?, removedPresets: [String]?, agents: AgentRegistry) {
        let presets = agents.presets
        guard let sync else {
            let named = copy.compactMap(agents.preset(named:)).map(\.path)
            var copied = copy.filter { agents.preset(named: $0) == nil }
            for line in agents.defaultCopy
            where !copied.contains(line) && named.contains(where: { Self.path(line, isIn: $0) }) {
                copied.append(line)
            }
            self.init(copied: copied, synced: named, presets: presets)
            return
        }
        self.init(copied: copy, synced: sync, removedPresets: removedPresets ?? [], presets: presets)
    }

    /// The lines, the synced first, each in the list's order.
    package var rows: [CopyRow] {
        synced.map { CopyRow(path: $0, mode: .sync) } + copied.map { CopyRow(path: $0, mode: .copy) }
    }

    /// The lines that `marks` name, in the order of ``rows``: a synced line by its normalized path, a copied
    /// one exactly as written, since `/.env` and `.env` find different files.
    package func rows(marked marks: [String]) -> [CopyRow] {
        let marks = Set(marks)
        return rows.filter { marks.contains($0.path) }
    }

    /// The presets synced without a line: neither a line of either mode nor removed.
    package var implicitPresets: [SyncPreset] {
        let named = Set(copied.map(Self.normalizedPath) + synced + removedPresets)
        return presets.filter { !named.contains($0.path) }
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
        for preset in presets where !named.contains(preset.path) {
            if let line = self.copied.first(where: { Self.normalizedPath($0) == preset.path }) {
                keptCopied.append(line)
            } else if self.synced.contains(preset.path) {
                keptSynced.append(preset.path)
            }
        }
        return WorkspaceCopyList(
            copied: keptCopied,
            synced: keptSynced,
            removedPresets: removedPresets.filter { !named.contains($0) },
            presets: presets
        )
    }

    /// Returns `path` without a leading `/` and trailing `/`, as synced paths are compared.
    package static func normalizedPath(_ path: String) -> String {
        var trimmed = Substring(path.trimming(.whitespaces))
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
