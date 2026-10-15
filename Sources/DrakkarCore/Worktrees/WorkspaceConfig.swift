import Foundation

/// A project's workspace settings: what to run when a workspace is made and removed, what to copy into it.
///
/// Read from `.drakkar/workspace.json`, plus `.worktreeinclude` for the copy list. Commands from the
/// repository run only after the user approves them; `commandHash` remembers that approval.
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

    /// Returns a stable key for a setup and teardown pair; a changed command gets a new key.
    package static func commandHash(setup: String?, teardown: String?) -> String {
        // The length prefix keeps a text moved from one command to the other from hashing the same.
        let setup = setup ?? ""
        return FNV1a.hex64("\(setup.utf8.count):\(setup)\(teardown ?? "")")
    }
}
