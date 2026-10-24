import Foundation

/// A project's workspace settings: what to run when a workspace is made and removed, what to copy into it.
///
/// Read from `.drakkar/workspace.json`, plus `.worktreeinclude` for the copy list. Commands from the
/// repository run only after the user approves them; ``WorkspaceCommands`` is what is remembered.
package struct WorkspaceConfig: Sendable, Hashable, Codable {
    package var setup: String?
    package var teardown: String?
    /// Paths and globs relative to the repository root, copied from the main checkout.
    package var copy: [String]?
    /// Paths relative to the repository root synced into workspaces (``CopyMode/synced``); `nil` in a
    /// file written before lines had modes (``WorkspaceCopyList/init(stored:sync:removedPresets:)``).
    package var sync: [String]?
    /// Presets the user removed from the copy list (``SyncPreset``).
    package var removedPresets: [String]?

    /// The settings file, relative to the repository root.
    package static let relativePath = ".drakkar/workspace.json"
    /// Claude Code's list of ignored files to copy into worktrees, relative to the repository root.
    package static let worktreeIncludePath = ".worktreeinclude"
    /// What is copied when the project names nothing: local env and agent settings that git ignores.
    ///
    /// `.claude/settings.local.json` is a workspace's own: a synced `.claude` never carries it.
    package static let defaultCopy = [".env*", ".claude/settings.local.json"]

    package init(
        setup: String? = nil,
        teardown: String? = nil,
        copy: [String]? = nil,
        sync: [String]? = nil,
        removedPresets: [String]? = nil
    ) {
        self.setup = setup
        self.teardown = teardown
        self.copy = copy
        self.sync = sync
        self.removedPresets = removedPresets
    }

    enum CodingKeys: String, CodingKey {
        case setup, teardown, copy, sync, removedPresets
    }

    /// Decodes the file leniently: unknown keys are ignored and a value of the wrong type counts as missing.
    ///
    /// - Throws: `DecodingError` only when the data is not a JSON object.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A hand-edited file with one bad value keeps the others.
        setup = try? values.decodeIfPresent(String.self, forKey: .setup)
        teardown = try? values.decodeIfPresent(String.self, forKey: .teardown)
        copy = try? values.decodeIfPresent([String].self, forKey: .copy)
        sync = try? values.decodeIfPresent([String].self, forKey: .sync)
        removedPresets = try? values.decodeIfPresent([String].self, forKey: .removedPresets)
    }

    /// Decodes `.drakkar/workspace.json`.
    ///
    /// - Throws: `DecodingError` when the data is not a JSON object.
    package static func decode(_ data: Data) throws -> WorkspaceConfig {
        try JSONDecoder().decode(WorkspaceConfig.self, from: data)
    }

    /// Returns true for a copy pattern that names the `.drakkar/` folder itself: `.drakkar`, `.drakkar/`,
    /// `/.drakkar` or `/.drakkar/`.
    ///
    /// Drakkar brings `.drakkar/` into workspaces and agent copies itself, so the copy list leaves such a
    /// pattern out.
    package static func namesDrakkarFolder(_ pattern: String) -> Bool {
        var trimmed = Substring(pattern.trimmingCharacters(in: .whitespaces))
        if trimmed.hasPrefix("/") { trimmed = trimmed.dropFirst() }
        if trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        return trimmed == ".drakkar"
    }

    /// Returns `patterns` without those that name the `.drakkar/` folder (``namesDrakkarFolder(_:)``).
    package static func withoutDrakkarFolder(_ patterns: [String]) -> [String] {
        patterns.filter { !namesDrakkarFolder($0) }
    }

    /// Returns the patterns of a `.worktreeinclude` file, in gitignore syntax.
    ///
    /// Blank lines and `#` comments are dropped; patterns, including `!` negations, are kept as written.
    package static func worktreeInclude(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: true) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// The setup and teardown pair as written in the file, the unit the user approves.
    package var commands: WorkspaceCommands {
        WorkspaceCommands(setup: setup, teardown: teardown)
    }

    /// Returns a setup or teardown as Drakkar keeps and compares it: trimmed, `nil` when blank.
    ///
    /// Every command saved in Drakkar goes through it, so `"npm ci\n"` and `"npm ci"` are one command.
    package static func normalizedCommand(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Returns a short key for a setup and teardown pair; a changed command gets a new key.
    ///
    /// Only an id for a pending question: a 64-bit hash can be forged, so approvals compare the text.
    package static func commandHash(setup: String?, teardown: String?) -> String {
        // The length prefix keeps a text moved from one command to the other from hashing the same.
        let setup = setup ?? ""
        return FNV1a.hex64("\(setup.utf8.count):\(setup)\(teardown ?? "")")
    }
}

/// What a save does to one key of the workspace settings.
package enum WorkspaceConfigChange<Value: Sendable & Hashable>: Sendable, Hashable {
    /// The key keeps what it has, or stays missing.
    case unchanged
    case set(Value)
    /// The key is removed.
    case clear
}

/// The setup and teardown of `.drakkar/workspace.json` exactly as the user saw them in "Run this setup?".
///
/// Approvals keep the whole text and compare it exactly: a file changed by one byte asks again. The
/// scripts the commands call live in `.drakkar/` next to the file, so their fingerprints are part of
/// what is approved.
package struct WorkspaceCommands: Sendable, Hashable, Codable {
    package var setup: String?
    package var teardown: String?
    /// SHA-256 of each file under `.drakkar/` except `workspace.json`, by path from the repository root.
    ///
    /// Approvals made before fingerprints existed decode with none, so a repository that has such files
    /// asks again.
    package var files: [String: String]

    package init(setup: String?, teardown: String?, files: [String: String] = [:]) {
        self.setup = setup
        self.teardown = teardown
        self.files = files
    }

    private enum CodingKeys: String, CodingKey {
        case setup, teardown, files
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        setup = try values.decodeIfPresent(String.self, forKey: .setup)
        teardown = try values.decodeIfPresent(String.self, forKey: .teardown)
        files = try values.decodeIfPresent([String: String].self, forKey: .files) ?? [:]
    }

    /// `WorkspaceConfig.commandHash` of the pair and its files, an id for the question, never a proof of
    /// approval.
    package var hash: String {
        let listing = files.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        return WorkspaceConfig.commandHash(setup: setup, teardown: (teardown ?? "") + "\u{0}" + listing)
    }

    /// The files whose content differs from what the user approved last, sorted; empty without an approval.
    ///
    /// - Parameter approved: The approved commands, the pair with the same text first.
    /// - Returns: Paths from the repository root, added, removed and modified alike.
    package func changedFiles(since approved: [WorkspaceCommands]) -> [String] {
        let previous = approved.last { $0.setup == setup && $0.teardown == teardown } ?? approved.last
        guard let previous else { return [] }
        return Set(files.keys).union(previous.files.keys)
            .filter { files[$0] != previous.files[$0] }
            .sorted()
    }
}

/// A setup or teardown saved in Drakkar that the user did not type, waiting for the user's Allow.
///
/// Kept apart from the user's own commands, never in their place with a mark of the author: an entry
/// that fails to read is then simply gone, and the user's commands run as before, while a lost mark
/// would make the other author's commands run as the user's. Each command waits on its own, with its
/// own author: the one that does not wait is the user's, as typed or allowed before.
package struct PendingWorkspaceCommands: Sendable, Hashable, Codable {
    /// Who wrote a command.
    package enum Author: Sendable, Hashable, Codable {
        /// An agent saved it with Drakkar's tool.
        case agent(AgentKind)
        /// It came from `.drakkar/workspace.json` when the settings moved to this Mac, not approved.
        case projectFile
    }

    /// One of the two commands of workspace settings.
    package enum Command: String, Sendable, Hashable, Codable, CaseIterable, CodingKeyRepresentable {
        case setup, teardown

        /// The value of `setup` or of `teardown`, whichever this command is.
        package func pick<Value>(setup: Value, teardown: Value) -> Value {
            switch self {
            case .setup: setup
            case .teardown: teardown
            }
        }
    }

    /// The author of each command that waits, never none.
    package private(set) var authors: [Command: Author]
    /// The setup while it waits; `nil` both when it does not and when it clears the user's.
    package private(set) var setup: String?
    /// The teardown while it waits; `nil` both when it does not and when it clears the user's.
    package private(set) var teardown: String?

    /// The commands that wait, never none.
    package var waiting: Set<Command> { Set(authors.keys) }

    /// The author of the waiting pair as one, for questions about both: an agent when one wrote either
    /// command, the project file only when every command that waits moved from it.
    package var by: Author {
        Command.allCases.compactMap { authors[$0] }.first { $0 != .projectFile } ?? .projectFile
    }

    /// Makes the commands that wait, both unless `waiting` says otherwise, all by one author.
    ///
    /// - Returns: `nil` when `waiting` is empty: nothing waits.
    package init?(by: Author, setup: String?, teardown: String?, waiting: Set<Command> = [.setup, .teardown]) {
        let authors = Dictionary(uniqueKeysWithValues: waiting.map { ($0, by) })
        self.init(authors: authors, setup: setup, teardown: teardown)
    }

    /// Makes the commands that wait, each by its author in `authors`.
    ///
    /// - Returns: `nil` when `authors` is empty: nothing waits.
    package init?(authors: [Command: Author], setup: String?, teardown: String?) {
        guard !authors.isEmpty else { return nil }
        self.init(nonEmpty: authors, setup: setup, teardown: teardown)
    }

    private init(nonEmpty authors: [Command: Author], setup: String?, teardown: String?) {
        self.authors = authors
        self.setup = authors[.setup] == nil ? nil : setup
        self.teardown = authors[.teardown] == nil ? nil : teardown
    }

    private enum CodingKeys: String, CodingKey {
        case authors, setup, teardown
        // Written before each command had its own author: one author of all the commands that wait.
        case by, waiting
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let authors: [Command: Author]
        if values.contains(.authors) {
            authors = try values.decode([Command: Author].self, forKey: .authors)
        } else {
            let author = try values.decode(Author.self, forKey: .by)
            let waiting = try values.decode(Set<Command>.self, forKey: .waiting)
            authors = Dictionary(uniqueKeysWithValues: waiting.map { ($0, author) })
        }
        guard
            let pending = PendingWorkspaceCommands(
                authors: authors,
                setup: try values.decodeIfPresent(String.self, forKey: .setup),
                teardown: try values.decodeIfPresent(String.self, forKey: .teardown)
            )
        else {
            throw DecodingError.dataCorruptedError(forKey: .authors, in: values, debugDescription: "Nothing waits.")
        }
        self = pending
    }

    package func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(authors, forKey: .authors)
        try values.encodeIfPresent(setup, forKey: .setup)
        try values.encodeIfPresent(teardown, forKey: .teardown)
    }

    /// True when `command` waits for Allow.
    package func waits(_ command: Command) -> Bool {
        authors[command] != nil
    }

    /// What stands for `command` now: its text while it waits, else `own`, the user's.
    package func command(_ command: Command, else own: String?) -> String? {
        waits(command) ? command.pick(setup: setup, teardown: teardown) : own
    }

    /// `pending` with `command` waiting as `text`, now by `author`; the other command waits as it did,
    /// by the author it had.
    package static func waiting(
        _ command: Command,
        as text: String?,
        by author: Author,
        besides pending: PendingWorkspaceCommands?
    ) -> PendingWorkspaceCommands {
        var authors = pending?.authors ?? [:]
        authors[command] = author
        return PendingWorkspaceCommands(
            nonEmpty: authors,
            setup: command == .setup ? text : pending?.setup,
            teardown: command == .teardown ? text : pending?.teardown
        )
    }

    /// These commands without `commands`, which no longer wait.
    ///
    /// - Returns: `nil` when nothing is left waiting.
    package func without(_ commands: Set<Command>) -> PendingWorkspaceCommands? {
        PendingWorkspaceCommands(
            authors: authors.filter { !commands.contains($0.key) },
            setup: setup,
            teardown: teardown
        )
    }
}
