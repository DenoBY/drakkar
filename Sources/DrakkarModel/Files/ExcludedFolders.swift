#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The folders the Files tree, Open file and Find in files leave out of a copy, read as `.gitignore` reads a folder
/// line, whatever the case: a name counts at any depth (`node_modules`), a name after `/` only at the root
/// (`/vendor`), a path is that one folder from the root (`storage/app`).
///
/// The root is the copy's and that of each repository nested in it, as the callers' `roots` say.
package struct ExcludedFolders: Codable, Sendable, Hashable {
    /// The lines in force, as written.
    package private(set) var patterns: [String]
    private var rules: [Rule]

    package init(patterns: [String]) {
        self.patterns = patterns
        rules = patterns.compactMap(Rule.init)
    }

    package init(from decoder: any Decoder) throws {
        self.init(patterns: try decoder.singleValueContainer().decode([String].self))
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(patterns)
    }

    /// The folders every project leaves out until the user removes one: tool and build folders, as an IDE's defaults.
    package static let builtIn: [String] =
        [
            ".build", ".cache", ".gradle", ".idea", ".mypy_cache", ".next", ".nuxt", ".pytest_cache", ".venv",
            ".vscode", "__pycache__", "Carthage", "DerivedData", "node_modules", "Pods", "venv",
        ] + ["/build", "/coverage", "/dist", "/target", "/vendor"]

    /// The built-in folders and nothing else: what a copy leaves out before the user changed a thing.
    package static let standard = ExcludedFolders(patterns: builtIn)

    /// The folders a project leaves out: the built-in ones the user kept and those added for every project, then the
    /// project's own marks, without the lines the project cancelled.
    ///
    /// - Parameters:
    ///   - settings: What the user changed for every project.
    ///   - marked: The project's own folders, each a path from the root such as `/docker` or `storage/app`.
    ///   - cancelled: Lines of every project the project does not leave out, such as `/vendor`.
    package init(settings: ExcludedFolderSettings, marked: [String] = [], cancelled: [String] = []) {
        let cancelledKeys = Set(cancelled.map(Self.key))
        let lines = settings.patterns + marked
        var seen = Set<String>()
        self.init(
            patterns: lines.filter { !cancelledKeys.contains(Self.key($0)) && seen.insert(Self.key($0)).inserted }
        )
    }

    /// Where a line counts.
    package enum Kind: Sendable, Hashable {
        /// A name, in any folder.
        case anyDepth
        /// A name after `/`, at the root only.
        case rootOnly
        /// A path from the root.
        case path
    }

    /// Where `pattern` counts, `nil` for a line that names no folder.
    package static func kind(of pattern: String) -> Kind? {
        Rule(pattern)?.kind
    }

    /// The form two lines are compared in: lowercased, without a trailing `/`.
    package static func key(_ pattern: String) -> String {
        var line = pattern.trimming(.whitespaces).lowercased()
        while line.count > 1, line.hasSuffix("/") { line.removeLast() }
        return line
    }

    /// The line a folder of the tree is marked with: `/docker` at the root, `storage/app` deeper.
    ///
    /// - Parameter folder: The folder's path from the copy's root, with or without the trailing `/`.
    /// - Returns: The line.
    package static func mark(for folder: String) -> String {
        let path = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        return path.contains("/") ? path : "/" + path
    }

    /// Returns whether a path relative to the copy's root lies in a folder left out.
    ///
    /// Only folders are matched, and a folder's own path ends with `/`: `vendor/` is left out, `vendor` alone is a
    /// file name.
    package func isExcluded(_ path: String) -> Bool {
        rule(for: path) != nil
    }

    /// Returns whether a path lies in a folder left out, counted from the copy's root and from each repository in it:
    /// in a folder of several repositories `web/vendor/` is left out as `vendor/` is.
    ///
    /// - Parameters:
    ///   - path: Relative to the copy's root.
    ///   - roots: Where the copy's nested repositories start, each ending with `/`: `web/`.
    /// - Returns: True when a line leaves it out.
    package func isExcluded(_ path: String, roots: [String]) -> Bool {
        pattern(leavingOut: path, roots: roots) != nil
    }

    /// The line that leaves out a path, counted from the copy's root and from each of `roots`; `nil` when none does.
    package func pattern(leavingOut path: String, roots: [String] = []) -> String? {
        if let rule = rule(for: path) { return rule.line }
        for root in roots where path.hasPrefix(root) {
            if let rule = rule(for: String(path.dropFirst(root.count))) { return rule.line }
        }
        return nil
    }

    /// The lines that leave the folder `folder` itself out: what Cancel exclusion takes off; empty when the folder is
    /// not left out, or lies inside a folder left out, where cancelling it would change nothing.
    ///
    /// - Parameters:
    ///   - folder: The folder's path from the copy's root, ending with `/`.
    ///   - roots: Where the copy's nested repositories start.
    /// - Returns: The lines, as written.
    package func patterns(leavingOutItself folder: String, roots: [String] = []) -> [String] {
        if let parent = Self.parent(of: folder), isExcluded(parent, roots: roots) { return [] }
        let starts = [""] + roots.filter { folder.hasPrefix($0) && folder != $0 }
        return rules.filter { rule in starts.contains { rule.matches(String(folder.dropFirst($0.count))) } }
            .map(\.line)
    }

    /// Whether the folder `folder` lies inside a folder left out: its menu neither marks nor cancels it.
    package func isInsideExcluded(_ folder: String, roots: [String] = []) -> Bool {
        Self.parent(of: folder).map { isExcluded($0, roots: roots) } ?? false
    }

    /// git pathspecs that leave these folders out of a search from the copy's root.
    package var pathspecs: [String] {
        rules.map { rule in
            switch rule.kind {
            case .anyDepth: ":(exclude,top,glob,icase)**/\(Self.escapingGlob(rule.folders[0]))/**"
            case .rootOnly, .path:
                ":(exclude,top,glob,icase)\(rule.folders.map(Self.escapingGlob).joined(separator: "/"))/**"
            }
        }
    }

    /// The names of the first few lines, for a hint: `node_modules, vendor, .idea`.
    package func names(_ count: Int) -> [String] {
        patterns.prefix(count).map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 }
    }

    private func rule(for path: String) -> Rule? {
        let folders = path.lowercased().split(separator: "/", omittingEmptySubsequences: false).dropLast()
            .map(String.init)
        guard !folders.isEmpty else { return nil }
        return rules.first { $0.matches(folders: folders) }
    }

    /// The folder holding `folder`, with its trailing `/`; `nil` at the root.
    private static func parent(of folder: String) -> String? {
        let parts = folder.split(separator: "/")
        guard parts.count > 1 else { return nil }
        return parts.dropLast().joined(separator: "/") + "/"
    }

    /// A folder name inside a glob pathspec: `*`, `?`, `[` and `\` match themselves.
    package static func escapingGlob(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "*?[]\\".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    /// One line, parsed.
    private struct Rule: Sendable, Hashable {
        var line: String
        var kind: Kind
        /// Its folders, lowercased.
        var folders: [String]

        init?(_ line: String) {
            let key = ExcludedFolders.key(line)
            let rooted = key.hasPrefix("/")
            let parts = (rooted ? String(key.dropFirst()) : key).split(separator: "/").map(String.init)
            guard !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." || $0.contains("*") }) else {
                return nil
            }
            self.line = line
            folders = parts
            kind = parts.count > 1 ? .path : rooted ? .rootOnly : .anyDepth
        }

        /// Whether a path whose folders, lowercased, are `folders` lies in this line's folder.
        func matches(folders path: [String]) -> Bool {
            switch kind {
            case .anyDepth: path.contains(folders[0])
            case .rootOnly, .path: path.count >= folders.count && Array(path.prefix(folders.count)) == folders
            }
        }

        /// Whether the folder `folder`, ending with `/`, is this line's folder itself.
        func matches(_ folder: String) -> Bool {
            let path = folder.lowercased().split(separator: "/").map(String.init)
            switch kind {
            case .anyDepth: return path.last == folders[0]
            case .rootOnly, .path: return path == folders
            }
        }
    }
}

/// What the user changed of the excluded folders for every project, kept in Settings.
package struct ExcludedFolderSettings: Codable, Sendable, Hashable {
    /// Lines the user added, newest first.
    package var added: [String]
    /// Built-in lines the user removed, as ``ExcludedFolders/builtIn`` writes them.
    package var removedBuiltIns: [String]

    package init(added: [String] = [], removedBuiltIns: [String] = []) {
        self.added = added
        self.removedBuiltIns = removedBuiltIns
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        added = (try? container.decodeIfPresent([String].self, forKey: .added)) ?? []
        removedBuiltIns = (try? container.decodeIfPresent([String].self, forKey: .removedBuiltIns)) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case added, removedBuiltIns
    }

    /// The built-in lines still in force.
    package var builtIns: [String] {
        let removed = Set(removedBuiltIns.map(ExcludedFolders.key))
        return ExcludedFolders.builtIn.filter { !removed.contains(ExcludedFolders.key($0)) }
    }

    /// Every line for every project: the user's first, then the built-in ones kept.
    package var patterns: [String] { added + builtIns }

    /// Why `line` cannot be added, `nil` when it can.
    package func problem(adding line: String) -> AddProblem? {
        let key = ExcludedFolders.key(line)
        guard !key.isEmpty, key != "/" else { return .empty }
        if key.contains("*") || key.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
            return .pattern
        }
        if removedBuiltIns.contains(where: { ExcludedFolders.key($0) == key }) { return .removedBuiltIn }
        if ExcludedFolders.builtIn.contains(where: { ExcludedFolders.key($0) == key }) { return .builtIn }
        if added.contains(where: { ExcludedFolders.key($0) == key }) { return .taken }
        return nil
    }

    /// Why a line is not added.
    package enum AddProblem: Sendable, Hashable {
        case empty, pattern, builtIn, removedBuiltIn, taken

        /// The red line under the list; `nil` for an empty line, which adds nothing.
        package var message: String? {
            switch self {
            case .empty: nil
            case .pattern: "A folder, not a pattern: no * or .."
            case .builtIn: "Already built-in"
            case .removedBuiltIn: "Built-in, removed: Restore brings it back"
            case .taken: "Already in the list"
            }
        }
    }
}
