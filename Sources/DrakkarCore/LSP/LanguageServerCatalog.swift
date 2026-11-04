import Foundation

/// One server entry with the built-in and user levels merged, disabled ones included.
package struct LanguageServerEntry: Sendable, Hashable {
    /// Registry entry name: `python`, `php-phpactor`.
    package var language: String
    package var config: LanguageServerConfig
    /// True when the user's `lsp.json` sets the command or adds the entry.
    package var commandFromUserFile: Bool

    package init(language: String, config: LanguageServerConfig, commandFromUserFile: Bool) {
        self.language = language
        self.config = config
        self.commandFromUserFile = commandFromUserFile
    }
}

/// What a look for every server found: the entries and where their binaries are.
package struct LanguageServerScan: Sendable, Hashable {
    package var entries: [LanguageServerEntry]
    /// The executable found for each entry's command, by entry name; a missing key is not installed.
    package var found: [String: String]
    /// The home folder, shown as `~` in paths.
    package var homeDirectory: String

    package init(entries: [LanguageServerEntry], found: [String: String], homeDirectory: String) {
        self.entries = entries
        self.found = found
        self.homeDirectory = homeDirectory
    }
}

/// A group of Settings › Languages, in the order the page shows them.
package enum LanguageServerGroup: Int, Sendable, Hashable, CaseIterable, Comparable {
    case installed
    case notInstalled
    case off

    /// The caps heading: `NOT INSTALLED`.
    package var title: String {
        switch self {
        case .installed: "INSTALLED"
        case .notInstalled: "NOT INSTALLED"
        case .off: "OFF"
        }
    }

    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One row of Settings › Languages: a server, its files and what was found for it.
package struct LanguageServerListing: Sendable, Hashable, Identifiable {
    /// What Drakkar found for a server.
    package enum Status: Sendable, Hashable {
        case installed(path: String)
        case notInstalled
        /// Disabled in `lsp.json`; `replacement` is the enabled server for the same files.
        case off(replacement: Replacement?)
    }

    /// The enabled server that serves the files of an off one: `PHP` with `intelephense`.
    package struct Replacement: Sendable, Hashable {
        package var name: String
        package var executable: String
    }

    /// Registry entry name.
    package var language: String
    /// `C, C++, Objective-C`, `PHP · phpactor`.
    package var name: String
    package var extensions: [String]
    package var command: [String]
    package var install: LanguageServerInstall?
    package var status: Status
    /// The command comes from the user's `lsp.json`.
    package var fromUserFile: Bool
    /// The home folder, for `~` in the found path.
    package var homeDirectory: String

    package var id: String { language }

    package var group: LanguageServerGroup {
        switch status {
        case .installed: .installed
        case .notInstalled: .notInstalled
        case .off: .off
        }
    }

    /// `.c .h .cc`; a whole file name such as `dockerfile` is capitalised: `Dockerfile .dockerfile`.
    package var extensionsText: String {
        extensions.map { $0.hasPrefix(".") ? $0 : $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// The command as Drakkar runs it: `pyright-langserver --stdio`.
    package var commandText: String { command.joined(separator: " ") }

    /// `Installed`, `Ships with Xcode`, `Not installed`, `Off`.
    package var statusText: String {
        switch status {
        case .installed: install == .xcode ? "Ships with Xcode" : "Installed"
        case .notInstalled: "Not installed"
        case .off: "Off"
        }
    }

    /// After the status: the path found, the install command, or why the server is off.
    package var detail: String {
        switch status {
        case .installed(let path):
            let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
            return !home.isEmpty && path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        case .notInstalled:
            return install?.instruction ?? "\(command.first ?? language) is not on PATH"
        case .off(let replacement):
            guard let replacement else { return "Turn it on in lsp.json" }
            return "\(replacement.name) uses \(replacement.executable); turn this one on in lsp.json"
        }
    }

    /// The command that installs the missing server; `nil` when it is installed, off or has no recipe.
    package var installCommand: String? {
        guard case .notInstalled = status else { return nil }
        return install?.instruction
    }

    /// True when the name, extensions, entry name or command contain `query`, ignoring case.
    package func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return [name, language, extensionsText, commandText].contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// Builds the rows of Settings › Languages from the config levels and what was found on disk.
package enum LanguageServerCatalog {
    /// Names of the built-in entries as the page shows them; other entries show their entry name.
    private static let names: [String: String] = [
        "bash": "Bash, Zsh", "c": "C, C++, Objective-C", "clojure": "Clojure", "css": "CSS",
        "dockerfile": "Dockerfile", "elixir": "Elixir", "go": "Go", "haskell": "Haskell", "html": "HTML",
        "java": "Java", "json": "JSON", "kotlin": "Kotlin", "lua": "Lua", "markdown": "Markdown", "perl": "Perl",
        "php": "PHP", "php-phpactor": "PHP · phpactor", "python": "Python", "ruby": "Ruby", "rust": "Rust",
        "scala": "Scala", "svelte": "Svelte", "swift": "Swift", "terraform": "Terraform",
        "typescript": "TypeScript, JavaScript", "vue": "Vue", "yaml": "YAML", "zig": "Zig",
    ]

    /// The name of an entry: `TypeScript, JavaScript` for `typescript`, `Mylang` for `mylang`.
    package static func name(of language: String) -> String {
        names[language] ?? language.prefix(1).uppercased() + language.dropFirst()
    }

    /// Merges the built-in level with the user's file, keeping disabled entries.
    ///
    /// A project's `.drakkar/workspace/lsp.json` is left out: it cannot change commands, and Settings
    /// belongs to no project.
    package static func entries(
        builtIn: LanguageServerConfigFile,
        user: LanguageServerConfigFile?
    ) -> [LanguageServerEntry] {
        var merged = builtIn.servers
        var fromUser: Set<String> = []
        for (language, config) in user?.servers ?? [:] {
            if let existing = merged[language] {
                merged[language] = existing.overridden(by: config)
                if config.command != nil { fromUser.insert(language) }
            } else {
                merged[language] = config
                fromUser.insert(language)
            }
        }
        return merged.keys.sorted().compactMap { language in
            guard let config = merged[language] else { return nil }
            return LanguageServerEntry(
                language: language,
                config: config,
                commandFromUserFile: fromUser.contains(language)
            )
        }
    }

    /// The rows of a scan: Installed, then Not installed, then Off, by name inside a group.
    ///
    /// Entries without a command start nothing and are left out.
    package static func listings(_ scan: LanguageServerScan) -> [LanguageServerListing] {
        let entries = scan.entries.filter { !($0.config.command ?? []).isEmpty }
        let enabled = entries.filter { $0.config.disabled != true }
        let rows = entries.map { entry in
            let config = entry.config
            let status: LanguageServerListing.Status
            if config.disabled == true {
                status = .off(replacement: replacement(for: entry, among: enabled))
            } else if let path = scan.found[entry.language] {
                status = .installed(path: path)
            } else {
                status = .notInstalled
            }
            return LanguageServerListing(
                language: entry.language,
                name: name(of: entry.language),
                extensions: config.extensions ?? [],
                command: config.command ?? [],
                install: config.install,
                status: status,
                fromUserFile: entry.commandFromUserFile,
                homeDirectory: scan.homeDirectory
            )
        }
        return rows.sorted { left, right in
            if left.group != right.group { return left.group < right.group }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    /// The rows matching `query`, by group; empty groups are left out.
    package static func grouped(
        _ listings: [LanguageServerListing],
        matching query: String
    ) -> [(group: LanguageServerGroup, rows: [LanguageServerListing])] {
        let shown = listings.filter { $0.matches(query) }
        return LanguageServerGroup.allCases.compactMap { group in
            let rows = shown.filter { $0.group == group }
            return rows.isEmpty ? nil : (group, rows)
        }
    }

    /// The line over the list: `9 of 27 installed · checked when this page opened`.
    ///
    /// - Parameters:
    ///   - listings: Every row, not only the ones a search shows.
    ///   - onRequest: The last look was Check again.
    /// - Returns: The line, naming when the look was made.
    package static func summary(_ listings: [LanguageServerListing], onRequest: Bool) -> String {
        let installed = listings.count { $0.group == .installed }
        let counted = listings.count { $0.group != .off }
        let count = "\(installed) of \(counted) installed"
        return onRequest ? "Checked just now · " + count : count + " · checked when this page opened"
    }

    /// The enabled entry that serves the files of a disabled one, as `PHP uses intelephense`.
    private static func replacement(
        for entry: LanguageServerEntry,
        among enabled: [LanguageServerEntry]
    ) -> LanguageServerListing.Replacement? {
        let suffixes = Set((entry.config.extensions ?? []).map { $0.lowercased() })
        guard
            let other = enabled.first(where: { candidate in
                (candidate.config.extensions ?? []).contains { suffixes.contains($0.lowercased()) }
            }),
            let executable = other.config.command?.first
        else { return nil }
        return LanguageServerListing.Replacement(name: name(of: other.language), executable: executable)
    }
}
