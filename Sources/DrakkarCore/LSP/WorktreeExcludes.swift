import Foundation

/// Tells language servers to skip the agents' in-repository worktrees.
///
/// `.claude/worktrees/<name>` holds full copies of the code; a server that indexes them finds every
/// symbol several times. Only servers with a documented exclude setting get one; servers without
/// one (typescript-language-server, for example) index the copies.
package enum WorktreeExcludes {
    /// Folders of the repository that hold worktrees, relative to the root.
    package static let folders = [".claude/worktrees", ".worktrees"]

    /// What to add to the server's `initializationOptions` and `settings`, by the server executable.
    package static func additions(
        forExecutable executable: String
    ) -> (initializationOptions: LSPAny?, settings: LSPAny?) {
        let name = (executable as NSString).lastPathComponent
        switch name {
        case "intelephense":
            let globs: [LSPAny] = folders.map { .string("**/\($0)/**") }
            return (nil, ["intelephense": ["files": ["exclude": .array(globs)]]])
        case "pyright-langserver", "basedpyright-langserver":
            // `exclude` replaces pyright's own default, so the default entries are kept.
            let globs: [LSPAny] = ["**/node_modules", "**/__pycache__", "**/.*"] + folders.map { .string("**/\($0)") }
            return (nil, ["python": ["analysis": ["exclude": .array(globs)]]])
        case "gopls":
            // `directoryFilters` replaces gopls's own default `-**/node_modules`.
            let filters: [LSPAny] = ["-**/node_modules"] + folders.map { .string("-\($0)") }
            return (["directoryFilters": .array(filters)], nil)
        case "rust-analyzer":
            let dirs: [LSPAny] = folders.map { .string($0) }
            return (["files": ["excludeDirs": .array(dirs)]], nil)
        default:
            return (nil, nil)
        }
    }
}

extension LSPAny {
    /// This value with `addition` merged in.
    ///
    /// Objects merge member by member, arrays as a union in order (this value's items first),
    /// anything else keeps this value. A user's `lsp.json` entry thus keeps its own settings and
    /// gains the exclude.
    package func merging(_ addition: LSPAny?) -> LSPAny {
        guard let addition else { return self }
        switch (self, addition) {
        case (.object(let own), .object(let extra)):
            var merged = own
            for (key, value) in extra {
                merged[key] = own[key].map { $0.merging(value) } ?? value
            }
            return .object(merged)
        case (.array(let own), .array(let extra)):
            return .array(own + extra.filter { !own.contains($0) })
        default:
            return self
        }
    }
}
