#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A project's workspace settings: what to run when a workspace is made, brought to the full setup and
/// removed, what to copy into it.
///
/// Read from `.drakkar/workspace/workspace.json`, plus an agent's copy-list file (``AgentProfile/copyListFile``) for
/// the copy list. Commands from the repository run only after the user approves them; ``WorkspaceCommands``
/// is what is remembered.
package struct WorkspaceConfig: Sendable, Hashable, Codable {
    package var setup: String?
    package var teardown: String?
    /// The command that brings a workspace made with the light ``setup`` to the full one, such as with
    /// the main checkout's real data; it runs only when the user or the agent asks.
    package var fullSetup: String?
    /// Paths and globs relative to the repository root, copied from the main checkout; `nil` copies
    /// ``AgentRegistry/defaultCopy``.
    package var copy: [String]?
    /// Paths relative to the repository root synced into workspaces (``CopyMode/sync``); `nil` in a
    /// file written before lines had modes (``WorkspaceCopyList/init(stored:sync:removedPresets:)``).
    package var sync: [String]?
    /// Presets the user removed from the copy list (``SyncPreset``).
    package var removedPresets: [String]?

    /// The folder of what Drakkar sends to workspaces, relative to the repository root.
    ///
    /// It holds the settings file and the scripts beside it; the rest of `.drakkar/` is not Drakkar's.
    package static let folderPath = ".drakkar/workspace"
    /// The settings file, relative to the repository root.
    package static let relativePath = folderPath + "/workspace.json"

    package init(
        setup: String? = nil,
        teardown: String? = nil,
        fullSetup: String? = nil,
        copy: [String]? = nil,
        sync: [String]? = nil,
        removedPresets: [String]? = nil
    ) {
        self.setup = setup
        self.teardown = teardown
        self.fullSetup = fullSetup
        self.copy = copy
        self.sync = sync
        self.removedPresets = removedPresets
    }

    enum CodingKeys: String, CodingKey {
        case setup, teardown, fullSetup, copy, sync, removedPresets
    }

    /// Decodes the file leniently: unknown keys are ignored and a value of the wrong type counts as missing.
    ///
    /// - Throws: `DecodingError` only when the data is not a JSON object.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A hand-edited file with one bad value keeps the others.
        setup = try? values.decodeIfPresent(String.self, forKey: .setup)
        teardown = try? values.decodeIfPresent(String.self, forKey: .teardown)
        fullSetup = try? values.decodeIfPresent(String.self, forKey: .fullSetup)
        copy = try? values.decodeIfPresent([String].self, forKey: .copy)
        sync = try? values.decodeIfPresent([String].self, forKey: .sync)
        removedPresets = try? values.decodeIfPresent([String].self, forKey: .removedPresets)
    }

    /// Decodes `.drakkar/workspace/workspace.json`.
    ///
    /// - Throws: `DecodingError` when the data is not a JSON object.
    package static func decode(_ data: Data) throws -> WorkspaceConfig {
        try JSONDecoder().decode(WorkspaceConfig.self, from: data)
    }

    /// Returns true for a copy pattern that names `.drakkar/workspace/` or the `.drakkar/` holding it, with or
    /// without the leading and trailing `/`.
    ///
    /// Drakkar brings `.drakkar/workspace/` into workspaces and agent copies itself, so the copy list leaves such a
    /// pattern out. A pattern for anything else in `.drakkar/` is the user's.
    package static func namesDrakkarFolder(_ pattern: String) -> Bool {
        var trimmed = Substring(pattern.trimming(.whitespaces))
        if trimmed.hasPrefix("/") { trimmed = trimmed.dropFirst() }
        if trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        return trimmed == folderPath || trimmed == ".drakkar"
    }

    /// Returns `patterns` without those that name the folder (``namesDrakkarFolder(_:)``).
    package static func withoutDrakkarFolder(_ patterns: [String]) -> [String] {
        patterns.filter { !namesDrakkarFolder($0) }
    }

    /// Returns the patterns of an agent's copy-list file (``AgentProfile/copyListFile``), in gitignore syntax.
    ///
    /// Blank lines and `#` comments are dropped; patterns, including `!` negations, are kept as written.
    package static func copyListPatterns(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: true) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
            .map { $0.trimming(.whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// The setup, teardown and full setup as written in the file, the unit the user approves.
    package var commands: WorkspaceCommands {
        WorkspaceCommands(setup: setup, teardown: teardown, fullSetup: fullSetup)
    }

    /// Returns a setup, teardown or full setup as Drakkar keeps and compares it: trimmed, `nil` when blank.
    ///
    /// Every command saved in Drakkar goes through it, so `"npm ci\n"` and `"npm ci"` are one command.
    package static func normalizedCommand(_ text: String?) -> String? {
        guard let trimmed = text?.trimming(.whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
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

extension WorkspaceConfigChange: Codable where Value: Codable {}

/// The setup, teardown and full setup of `.drakkar/workspace/workspace.json` exactly as the user saw them in "Run
/// this setup?".
///
/// Approvals keep the whole text and compare it exactly: a file changed by one byte asks again. The
/// scripts the commands call live in `.drakkar/workspace/` next to the file, so their fingerprints are part of
/// what is approved.
package struct WorkspaceCommands: Sendable, Hashable, Codable {
    package var setup: String?
    package var teardown: String?
    /// Approvals made before the full setup existed decode with none, so they still hold for settings
    /// without one.
    package var fullSetup: String?
    /// SHA-256 of each file under `.drakkar/workspace/` except `workspace.json`, by path from the repository root.
    ///
    /// Approvals made before fingerprints existed decode with none, so a repository that has such files
    /// asks again.
    package var files: [String: String]

    package init(setup: String?, teardown: String?, fullSetup: String? = nil, files: [String: String] = [:]) {
        self.setup = setup
        self.teardown = teardown
        self.fullSetup = fullSetup
        self.files = files
    }

    private enum CodingKeys: String, CodingKey {
        case setup, teardown, fullSetup, files
    }

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        setup = try values.decodeIfPresent(String.self, forKey: .setup)
        teardown = try values.decodeIfPresent(String.self, forKey: .teardown)
        fullSetup = try values.decodeIfPresent(String.self, forKey: .fullSetup)
        files = try values.decodeIfPresent([String: String].self, forKey: .files) ?? [:]
    }

    /// `WorkspaceConfig.commandHash` of the commands and their files, an id for the question, never a
    /// proof of approval.
    ///
    /// Without a full setup it is the hash of the pair as before the full setup existed.
    package var hash: String {
        let listing = files.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        // Length-prefixed as the setup is, so a text moved between commands hashes differently.
        let full = fullSetup.map { "\u{0}\($0.utf8.count):\($0)" } ?? ""
        return WorkspaceConfig.commandHash(setup: setup, teardown: (teardown ?? "") + "\u{0}" + listing + full)
    }

    /// The files whose content differs from what the user approved last, sorted; empty without an approval.
    ///
    /// - Parameter approved: The approved commands, those with the same text first.
    /// - Returns: Paths from the repository root, added, removed and modified alike.
    package func changedFiles(since approved: [WorkspaceCommands]) -> [String] {
        let previous =
            approved.last { $0.setup == setup && $0.teardown == teardown && $0.fullSetup == fullSetup }
            ?? approved.last
        guard let previous else { return [] }
        return Set(files.keys).union(previous.files.keys)
            .filter { files[$0] != previous.files[$0] }
            .sorted()
    }
}

/// A setup, teardown or full setup saved in Drakkar that the user did not type, waiting for the user's Allow.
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
        /// It came from `.drakkar/workspace/workspace.json` when the settings moved to this Mac, not approved.
        case projectFile
    }

    /// One of the three commands of workspace settings.
    package enum Command: String, Sendable, Hashable, Codable, CaseIterable, CodingKeyRepresentable {
        case setup, teardown, fullSetup

        /// The value of `setup`, `teardown` or `fullSetup`, whichever this command is.
        package func pick<Value>(setup: Value, teardown: Value, fullSetup: Value) -> Value {
            switch self {
            case .setup: setup
            case .teardown: teardown
            case .fullSetup: fullSetup
            }
        }
    }

    /// The author of each command that waits, never none.
    package private(set) var authors: [Command: Author]
    /// The setup while it waits; `nil` both when it does not and when it clears the user's.
    package private(set) var setup: String?
    /// The teardown while it waits; `nil` both when it does not and when it clears the user's.
    package private(set) var teardown: String?
    /// The full setup while it waits; `nil` both when it does not and when it clears the user's.
    package private(set) var fullSetup: String?
    /// The text each removal was saved over, normalized.
    ///
    /// In `.drakkar/workspace/workspace.json` a removal holds only while the file still has this text: Allow must not
    /// take away a command someone wrote there since.
    private var removedTexts: [Command: String]

    /// The commands that wait, never none.
    package var waiting: Set<Command> { Set(authors.keys) }

    /// The author of the waiting commands as one, for questions about them all: an agent when one wrote
    /// any command, the project file only when every command that waits moved from it.
    package var by: Author {
        Command.allCases.compactMap { authors[$0] }.first { $0 != .projectFile } ?? .projectFile
    }

    /// Makes the commands that wait, setup and teardown unless `waiting` says otherwise, all by one author.
    ///
    /// - Returns: `nil` when `waiting` is empty: nothing waits.
    package init?(
        by: Author,
        setup: String?,
        teardown: String?,
        fullSetup: String? = nil,
        waiting: Set<Command> = [.setup, .teardown]
    ) {
        let authors = Dictionary(uniqueKeysWithValues: waiting.map { ($0, by) })
        self.init(authors: authors, setup: setup, teardown: teardown, fullSetup: fullSetup)
    }

    /// Makes the commands that wait, each by its author in `authors`.
    ///
    /// - Returns: `nil` when `authors` is empty: nothing waits.
    package init?(
        authors: [Command: Author],
        setup: String?,
        teardown: String?,
        fullSetup: String? = nil,
        removedTexts: [Command: String] = [:]
    ) {
        guard !authors.isEmpty else { return nil }
        self.init(nonEmpty: authors, setup: setup, teardown: teardown, fullSetup: fullSetup, removedTexts: removedTexts)
    }

    private init(
        nonEmpty authors: [Command: Author],
        setup: String?,
        teardown: String?,
        fullSetup: String?,
        removedTexts: [Command: String]
    ) {
        self.authors = authors
        self.setup = authors[.setup] == nil ? nil : setup
        self.teardown = authors[.teardown] == nil ? nil : teardown
        self.fullSetup = authors[.fullSetup] == nil ? nil : fullSetup
        self.removedTexts = [:]
        // Only a command that still waits to go keeps the text it goes over.
        self.removedTexts = removedTexts.filter { removes($0.key) }
    }

    private enum CodingKeys: String, CodingKey {
        case authors, setup, teardown, fullSetup, removedTexts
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
                teardown: try values.decodeIfPresent(String.self, forKey: .teardown),
                fullSetup: try values.decodeIfPresent(String.self, forKey: .fullSetup),
                removedTexts: try values.decodeIfPresent([Command: String].self, forKey: .removedTexts) ?? [:]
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
        try values.encodeIfPresent(fullSetup, forKey: .fullSetup)
        if !removedTexts.isEmpty { try values.encode(removedTexts, forKey: .removedTexts) }
    }

    /// True when `command` waits for Allow.
    package func waits(_ command: Command) -> Bool {
        authors[command] != nil
    }

    /// What the box shows for `command`: its text while it waits, `nil` when it waits to go, else `own`,
    /// the user's.
    package func command(_ command: Command, else own: String?) -> String? {
        waits(command) ? command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup) : own
    }

    /// True when `command` waits to go rather than for a new text.
    package func removes(_ command: Command) -> Bool {
        waits(command) && WorkspaceConfig.normalizedCommand(self.command(command, else: nil)) == nil
    }

    /// What runs for `command` now: the text it waits with, else `own`, which also keeps running while
    /// the command waits to go.
    package func running(_ command: Command, else own: String?) -> String? {
        removes(command) ? own : self.command(command, else: own)
    }

    /// True when any command waits for a new text, which runs only once allowed; those that wait to go
    /// keep what already runs.
    package var hasNewText: Bool { waiting.contains { !removes($0) } }

    /// The author of `command` while it waits.
    package func author(of command: Command) -> Author? { authors[command] }

    /// The text the removal of `command` was saved over, `nil` for a record kept before removals held it.
    package func removedText(of command: Command) -> String? { removedTexts[command] }

    /// These commands, each waiting to go named with the text it goes over in `texts`, unless it holds one.
    package func holdingRemovedTexts(_ texts: [Command: String]) -> PendingWorkspaceCommands {
        var pending = self
        pending.removedTexts = texts.filter { removes($0.key) }.merging(removedTexts) { _, held in held }
        return pending
    }

    /// `pending` with `command` waiting as `text`, now by `author`; the other commands wait as they did,
    /// by the authors they had.
    ///
    /// - Parameters:
    ///   - command: The command that waits.
    ///   - text: Its new text, `nil` when it waits to go.
    ///   - removed: With no `text`, what the command goes over (``removedText(of:)``).
    ///   - author: Who saved it.
    ///   - pending: What waits already.
    /// - Returns: All of it, this command included.
    package static func waiting(
        _ command: Command,
        as text: String?,
        removing removed: String? = nil,
        by author: Author,
        besides pending: PendingWorkspaceCommands?
    ) -> PendingWorkspaceCommands {
        var authors = pending?.authors ?? [:]
        authors[command] = author
        var removedTexts = pending?.removedTexts ?? [:]
        removedTexts[command] = removed.flatMap(WorkspaceConfig.normalizedCommand)
        return PendingWorkspaceCommands(
            nonEmpty: authors,
            setup: command == .setup ? text : pending?.setup,
            teardown: command == .teardown ? text : pending?.teardown,
            fullSetup: command == .fullSetup ? text : pending?.fullSetup,
            removedTexts: removedTexts
        )
    }

    /// These commands without `commands`, which no longer wait.
    ///
    /// - Returns: `nil` when nothing is left waiting.
    package func without(_ commands: Set<Command>) -> PendingWorkspaceCommands? {
        PendingWorkspaceCommands(
            authors: authors.filter { !commands.contains($0.key) },
            setup: setup,
            teardown: teardown,
            fullSetup: fullSetup,
            removedTexts: removedTexts
        )
    }
}

/// Setup, full setup or teardown saved by someone other than the user, waiting for the user's Allow.
package struct WorkspaceCommandsAwaitingAllow: Sendable, Hashable {
    /// The author of the pair as one (``PendingWorkspaceCommands/by``): the project file only when
    /// every command that waits moved from it.
    package var by: PendingWorkspaceCommands.Author
    /// The commands as the box shows them, with the fingerprints of `.drakkar/workspace/`.
    ///
    /// The user's own stand beside those that wait, none for one that waits to go. Allow applies them only
    /// while they are still exactly these.
    package var commands: WorkspaceCommands
    /// The commands that wait; the others in ``commands`` are the user's own.
    package var waiting: Set<PendingWorkspaceCommands.Command> = [.setup, .teardown]

    package init(
        by: PendingWorkspaceCommands.Author,
        commands: WorkspaceCommands,
        waiting: Set<PendingWorkspaceCommands.Command> = [.setup, .teardown]
    ) {
        self.by = by
        self.commands = commands
        self.waiting = waiting
    }

    /// The commands that wait to go; what they would remove keeps running until Allow.
    package var removals: Set<PendingWorkspaceCommands.Command> {
        waiting.filter { command in
            command.pick(setup: commands.setup, teardown: commands.teardown, fullSetup: commands.fullSetup) == nil
        }
    }

    /// True when any command waits for a new text, which runs only once allowed.
    package var hasNewText: Bool { waiting != removals }
}
