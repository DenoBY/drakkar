import DrakkarModel
import Foundation

/// How to install a language server, shown to the user when it is missing; Drakkar never installs it.
package enum LanguageServerInstall: Sendable, Hashable, Codable {
    case brew(String)
    case npm(String)
    /// Ships with Xcode or its command line tools.
    case xcode

    /// The command or action to show: `brew install pyright`.
    package var instruction: String {
        switch self {
        case .brew(let formula): "brew install \(formula)"
        case .npm(let package): "npm install -g \(package)"
        case .xcode: "xcode-select --install"
        }
    }

    /// Parses `brew <formula>`, `npm <package>` or `xcode`.
    package init?(recipe: String) {
        let parts = recipe.split(separator: " ", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count) {
        case ("xcode", 1): self = .xcode
        case ("brew", 2): self = .brew(parts[1])
        case ("npm", 2): self = .npm(parts[1])
        default: return nil
        }
    }

    /// The install whose instruction ends a ``LanguageServerSpec/notInstalledMessage``; `nil` when
    /// the message names none.
    package init?(notInstalledMessage message: String) {
        guard let colon = message.range(of: ": ", options: .backwards) else { return nil }
        let instruction = String(message[colon.upperBound...])
        let last = String(instruction.split(separator: " ").last ?? "")
        guard let install = [Self.brew(last), .npm(last), .xcode].first(where: { $0.instruction == instruction })
        else { return nil }
        self = install
    }

    /// The recipe as written in `lsp.json`: `brew <formula>`, `npm <package>` or `xcode`.
    package var recipe: String {
        switch self {
        case .brew(let formula): "brew \(formula)"
        case .npm(let package): "npm \(package)"
        case .xcode: "xcode"
        }
    }

    package init(from decoder: any Decoder) throws {
        let recipe = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = Self(recipe: recipe) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unknown install recipe \(recipe)"
                )
            )
        }
        self = parsed
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(recipe)
    }
}

/// Where the server's project root is.
package enum RootsMode: String, Sendable, Hashable, Codable {
    /// The nearest ancestor of the file holding a root marker, never above the repository root.
    case nearest
    /// Always the repository root: a monorepo with two `composer.json` would start two servers otherwise.
    case git
}

/// One server entry of `lsp.json`; every field is optional so a nearer file can override single fields.
///
/// The file is `{"servers": {"<language>": {…}}}`. Levels, nearer overriding farther field by field
/// (like Helix's `languages.toml`): built-in defaults, then
/// `~/Library/Application Support/Drakkar/lsp.json`, then `<repo>/.drakkar/workspace/lsp.json`.
package struct LanguageServerConfig: Sendable, Hashable, Codable {
    /// File name suffixes, `.blade.php` style compounds allowed; matched case-insensitively.
    package var extensions: [String]?
    /// Interpreter names for files without an extension (`#!/usr/bin/env python3`).
    package var shebangs: [String]?
    /// `languageId` for the server when it differs from the entry name.
    package var languageId: String?
    /// Executable and arguments; `${ROOT}`, `${CACHE}`, `${HOME}`, `${env:VAR}` are substituted.
    package var command: [String]?
    package var install: LanguageServerInstall?
    /// Files that mark a project root.
    package var roots: [String]?
    package var rootsMode: RootsMode?
    package var initializationOptions: JSONValue?
    /// Answer to `workspace/configuration`, also sent once in `didChangeConfiguration`.
    package var settings: JSONValue?
    package var env: [String: String]?
    /// Custom notification a server sends when indexing starts, for servers without `$/progress`.
    package var busyNotification: String?
    /// Custom notification a server sends when indexing ends.
    package var readyNotification: String?
    /// Seconds to wait for a definition or completion answer.
    package var timeout: Double?
    /// Seconds to wait for a polite `shutdown` before terminating.
    package var shutdownWait: Double?
    package var disabled: Bool?

    package init(
        extensions: [String]? = nil,
        shebangs: [String]? = nil,
        languageId: String? = nil,
        command: [String]? = nil,
        install: LanguageServerInstall? = nil,
        roots: [String]? = nil,
        rootsMode: RootsMode? = nil,
        initializationOptions: JSONValue? = nil,
        settings: JSONValue? = nil,
        env: [String: String]? = nil,
        busyNotification: String? = nil,
        readyNotification: String? = nil,
        timeout: Double? = nil,
        shutdownWait: Double? = nil,
        disabled: Bool? = nil
    ) {
        self.extensions = extensions
        self.shebangs = shebangs
        self.languageId = languageId
        self.command = command
        self.install = install
        self.roots = roots
        self.rootsMode = rootsMode
        self.initializationOptions = initializationOptions
        self.settings = settings
        self.env = env
        self.busyNotification = busyNotification
        self.readyNotification = readyNotification
        self.timeout = timeout
        self.shutdownWait = shutdownWait
        self.disabled = disabled
    }

    /// Returns this entry with every field `nearer` sets replacing the one here, whole.
    package func overridden(by nearer: LanguageServerConfig) -> LanguageServerConfig {
        LanguageServerConfig(
            extensions: nearer.extensions ?? extensions,
            shebangs: nearer.shebangs ?? shebangs,
            languageId: nearer.languageId ?? languageId,
            command: nearer.command ?? command,
            install: nearer.install ?? install,
            roots: nearer.roots ?? roots,
            rootsMode: nearer.rootsMode ?? rootsMode,
            initializationOptions: nearer.initializationOptions ?? initializationOptions,
            settings: nearer.settings ?? settings,
            env: nearer.env ?? env,
            busyNotification: nearer.busyNotification ?? busyNotification,
            readyNotification: nearer.readyNotification ?? readyNotification,
            timeout: nearer.timeout ?? timeout,
            shutdownWait: nearer.shutdownWait ?? shutdownWait,
            disabled: nearer.disabled ?? disabled
        )
    }
}

/// The contents of an `lsp.json` file.
package struct LanguageServerConfigFile: Sendable, Hashable, Codable {
    package var servers: [String: LanguageServerConfig]

    package init(servers: [String: LanguageServerConfig]) {
        self.servers = servers
    }

    /// Parses a file's bytes.
    ///
    /// - Throws: `DecodingError` when the JSON does not have the expected shape.
    package init(data: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: data)
    }

    /// Returns the file without the fields that decide what runs, for a file inside a repository.
    ///
    /// Opening a cloned repository must not execute code it ships: `command` and `env` pick the
    /// program, `initializationOptions` and `settings` can point a server at interpreters and
    /// plugins, and `install` is a command the user is invited to type. Only the built-in registry
    /// and the user's own file may set them.
    ///
    /// - Returns: The restricted file and the dropped fields as `language.field`, sorted.
    package func restrictedToRepository() -> (file: LanguageServerConfigFile, ignored: [String]) {
        var ignored: [String] = []
        var servers: [String: LanguageServerConfig] = [:]
        for (language, config) in self.servers {
            var safe = config
            let dropped: [(String, Bool)] = [
                ("command", config.command != nil), ("env", config.env != nil), ("install", config.install != nil),
                ("initializationOptions", config.initializationOptions != nil), ("settings", config.settings != nil),
            ]
            ignored += dropped.filter(\.1).map { "\(language).\($0.0)" }
            safe.command = nil
            safe.env = nil
            safe.install = nil
            safe.initializationOptions = nil
            safe.settings = nil
            servers[language] = safe
        }
        return (LanguageServerConfigFile(servers: servers), ignored.sorted())
    }
}

/// A server entry with every level merged and placeholders expanded, ready to start.
package struct LanguageServerSpec: Sendable, Hashable {
    package static let defaultTimeout = 5.0
    package static let defaultShutdownWait = 0.15

    /// Registry entry name: `python`, `typescript`, `php`.
    package var language: String
    package var languageId: String
    package var command: [String]
    package var install: LanguageServerInstall?
    package var roots: [String]
    package var rootsMode: RootsMode
    package var initializationOptions: JSONValue?
    package var settings: JSONValue?
    package var env: [String: String]
    package var busyNotification: String?
    package var readyNotification: String?
    package var timeout: Duration
    package var shutdownWait: Duration

    /// The text to show when the server binary is missing.
    package var notInstalledMessage: String {
        let name = command.first ?? language
        guard let install else { return "\(name) not installed" }
        if install == .xcode { return "\(name) not installed — it ships with Xcode: \(install.instruction)" }
        return "\(name) not installed — run: \(install.instruction)"
    }

    /// The text to show when the server binary is missing on a server: the install command is this Mac's, so it is
    /// not named.
    ///
    /// - Parameter machine: The server's name.
    /// - Returns: The text.
    package func notFoundMessage(on machine: String) -> String {
        "\(command.first ?? language) not found on \(machine) — install it there, in a folder on PATH"
    }
}

/// Values for `${…}` placeholders in commands, options and settings.
package struct PlaceholderValues: Sendable, Hashable {
    /// Project root of the server.
    package var root: String
    /// Directory for the server's own index of this project.
    package var cache: String
    package var home: String
    /// The app's environment, for `${env:VAR}`.
    package var environment: [String: String]

    package init(root: String, cache: String, home: String, environment: [String: String]) {
        self.root = root
        self.cache = cache
        self.home = home
        self.environment = environment
    }

    /// Expands `${ROOT}`, `${CACHE}`, `${HOME}` and `${env:VAR}` in `value`.
    ///
    /// One pass from left to right: substituted text is never scanned again, so a value that
    /// itself contains `${…}` stays literal. Unknown placeholders are kept as written.
    package func expand(_ value: String) -> String {
        var result = ""
        var rest = value[...]
        while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
            result += rest[..<open.lowerBound]
            let name = rest[open.upperBound..<close]
            result += replacement(for: name) ?? String(rest[open.lowerBound...close])
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    private func replacement(for name: Substring) -> String? {
        switch name {
        case "ROOT": root
        case "CACHE": cache
        case "HOME": home
        case let name where name.hasPrefix("env:"): environment[String(name.dropFirst(4))] ?? ""
        default: nil
        }
    }

    /// Expands placeholders in every string of a JSON value; a string that expands to nothing
    /// is dropped, so an unset `${env:LICENCE}` does not send an empty key.
    package func expand(_ value: JSONValue) -> JSONValue? {
        switch value {
        case .string(let text):
            let expanded = expand(text)
            return expanded.isEmpty && !text.isEmpty ? nil : .string(expanded)
        case .array(let items):
            return .array(items.compactMap(expand))
        case .object(let members):
            return .object(members.compactMapValues(expand))
        default:
            return value
        }
    }
}

/// The merged server registry: which server handles a file and how to start it.
package struct LanguageServerRegistry: Sendable {
    /// Merged entries in declaration order; later ones win ties in file matching.
    package private(set) var entries: [(language: String, config: LanguageServerConfig)]

    /// Merges config levels, farthest first; disabled entries are left out.
    package init(levels: [LanguageServerConfigFile]) {
        var order: [String] = []
        var merged: [String: LanguageServerConfig] = [:]
        for level in levels {
            // Dictionary order is random; sorting keeps matching deterministic within one file.
            for language in level.servers.keys.sorted() {
                guard let config = level.servers[language] else { continue }
                if let existing = merged[language] {
                    merged[language] = existing.overridden(by: config)
                } else {
                    order.append(language)
                    merged[language] = config
                }
            }
        }
        entries = order.compactMap { language in
            guard let config = merged[language], config.disabled != true else { return nil }
            return (language, config)
        }
    }

    /// The registry with only the built-in defaults.
    package static let builtIn = LanguageServerRegistry(levels: [BuiltInLanguageServers.file])

    /// Finds the language of a file by name, or by its shebang when it has no matching extension.
    ///
    /// A compound extension beats a simple one (`.blade.php` over `.php`); at equal length the
    /// later entry wins, so entries from nearer config files beat built-in ones.
    ///
    /// - Parameters:
    ///   - path: The file path or name.
    ///   - firstLine: The first line of the file, for scripts without an extension.
    /// - Returns: The registry entry name, `nil` when no entry matches.
    package func language(forPath path: String, firstLine: String = "") -> String? {
        let name = (path as NSString).lastPathComponent.lowercased()
        var best: (length: Int, language: String)?
        for (language, config) in entries {
            for suffix in config.extensions ?? [] where name.hasSuffix(suffix.lowercased()) {
                if suffix.count >= best?.length ?? 0 {
                    best = (suffix.count, language)
                }
            }
        }
        if let best { return best.language }
        return language(forShebang: firstLine)
    }

    private func language(forShebang line: String) -> String? {
        guard line.hasPrefix("#!") else { return nil }
        // `#!/usr/bin/env python3` and `#!/bin/bash -e`: the interpreter is the last path
        // component of a word; flags are ignored.
        let words = Set(
            line.dropFirst(2).split(separator: " ").filter { !$0.hasPrefix("-") }.map {
                ($0 as Substring).split(separator: "/").last.map { String($0).lowercased() } ?? ""
            }
        )
        return entries.first { _, config in
            (config.shebangs ?? []).contains { words.contains($0.lowercased()) }
        }?.language
    }

    /// The raw merged entry for a language.
    package func config(for language: String) -> LanguageServerConfig? {
        entries.first { $0.language == language }?.config
    }

    /// Builds the spec for a language with placeholders expanded; `nil` when it has no command.
    ///
    /// - Parameters:
    ///   - language: The language's name.
    ///   - placeholders: The values of the placeholders.
    ///   - worktreeFolders: The folders of the repository that hold worktrees, which a server with an
    ///     exclude setting skips (``WorktreeExcludes/folders(agents:)``).
    /// - Returns: The spec.
    package func spec(
        for language: String,
        placeholders: PlaceholderValues,
        worktreeFolders: [String] = []
    ) -> LanguageServerSpec? {
        guard let config = config(for: language), let command = config.command, !command.isEmpty else { return nil }
        let expandedCommand = command.map(placeholders.expand)
        let options = WorktreeExcludes.applied(
            forExecutable: expandedCommand.first ?? "",
            initializationOptions: config.initializationOptions.flatMap(placeholders.expand),
            settings: config.settings.flatMap(placeholders.expand),
            folders: worktreeFolders
        )
        return LanguageServerSpec(
            language: language,
            languageId: config.languageId ?? language,
            command: expandedCommand,
            install: config.install,
            roots: config.roots ?? [],
            rootsMode: config.rootsMode ?? .nearest,
            initializationOptions: options.initializationOptions,
            settings: options.settings,
            env: (config.env ?? [:]).mapValues(placeholders.expand),
            busyNotification: config.busyNotification,
            readyNotification: config.readyNotification,
            timeout: Self.wait(config.timeout, default: LanguageServerSpec.defaultTimeout),
            shutdownWait: Self.wait(config.shutdownWait, default: LanguageServerSpec.defaultShutdownWait)
        )
    }

    // `lsp.json` can come with a cloned repository: a wait out of range must not trap `Duration`.
    private static let sensibleWait = 0.05...600.0

    private static func wait(_ seconds: Double?, default fallback: Double) -> Duration {
        guard let seconds, seconds.isFinite, seconds > 0 else { return .seconds(fallback) }
        return .seconds(min(max(seconds, sensibleWait.lowerBound), sensibleWait.upperBound))
    }
}
