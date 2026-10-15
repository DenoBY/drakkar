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

    /// The settings file, relative to the repository root.
    package static let relativePath = ".drakkar/workspace.json"
    /// Claude Code's list of ignored files to copy into worktrees, relative to the repository root.
    package static let worktreeIncludePath = ".worktreeinclude"
    /// What is copied when the project names nothing: local env and agent settings that git ignores.
    package static let defaultCopy = [".env*", ".claude/settings.local.json", "CLAUDE.local.md"]

    package init(setup: String? = nil, teardown: String? = nil, copy: [String]? = nil) {
        self.setup = setup
        self.teardown = teardown
        self.copy = copy
    }

    enum CodingKeys: String, CodingKey {
        case setup, teardown, copy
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
    }

    /// Decodes `.drakkar/workspace.json`.
    ///
    /// - Throws: `DecodingError` when the data is not a JSON object.
    package static func decode(_ data: Data) throws -> WorkspaceConfig {
        try JSONDecoder().decode(WorkspaceConfig.self, from: data)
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

    /// Returns a short key for a setup and teardown pair; a changed command gets a new key.
    ///
    /// Only an id for a pending question: a 64-bit hash can be forged, so approvals compare the text.
    package static func commandHash(setup: String?, teardown: String?) -> String {
        // The length prefix keeps a text moved from one command to the other from hashing the same.
        let setup = setup ?? ""
        return FNV1a.hex64("\(setup.utf8.count):\(setup)\(teardown ?? "")")
    }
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
