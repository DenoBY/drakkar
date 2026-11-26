/// What of the Mac's Claude Code `settings.json` a server's Claude Code takes, and how it lands in the server's own.
///
/// What goes is what does not need the Mac: `env`, `permissions`, `model` and the other plain keys. What stays names
/// the Mac's programs and files: hooks, the status line, credential helpers, plugins installed on the Mac, and any
/// value with a Mac path. Drakkar puts its own hooks and status line in each agent's `--settings`, the sign-in is
/// chosen per machine, and the proxy is each server's own (Settings › Proxy, `claude.proxy.set`), so neither a
/// variable of a sign-in nor one of a proxy goes either.
package enum ClaudeSettingsTransfer {
    /// Keys that run a program or name a file of the Mac, or name plugins installed in the Mac's `~/.claude`.
    static let macBoundKeys: Set<String> = [
        "hooks", "statusLine", "apiKeyHelper", "awsAuthRefresh", "awsCredentialExport", "otelHeadersHelper",
        "fileSuggestion", "enabledPlugins", "extraKnownMarketplaces",
    ]

    /// Variables of `env` that sign in or point Claude Code at its folders: each machine has its own.
    static let machineVariables: Set<String> = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CONFIG_DIR",
        "CLAUDE_CODE_PROJECT_DIR_NAME",
    ]

    /// Variables of `env` that set a proxy: the host gives its agents the proxy the client chose for the server.
    package static let proxyVariables = ClaudeSettingsEnvironment.proxyNames

    /// Lists of `permissions` whose items may name paths: an item with a Mac path stays, the rest go.
    static let permissionLists: Set<String> = ["allow", "deny", "ask", "additionalDirectories"]

    /// The beginnings of paths that exist only on a Mac.
    static let macPathMarks = ["/Users/", "/Applications/", "/Library/", "/Volumes/", "/opt/homebrew/", "/System/"]

    /// The Mac's settings as a server takes them.
    package struct Carried: Sendable, Hashable {
        /// The keys and values that go.
        package var settings: [String: JSONValue]
        /// What stays on the Mac, in the order of the keys.
        package var skipped: [ClaudeSettingsSkip]
    }

    /// Sorts the Mac's settings into what goes to a server and what stays.
    ///
    /// - Parameter mac: The top-level object of the Mac's `~/.claude/settings.json`.
    /// - Returns: The keys that go and the ones skipped, each with why.
    package static func carried(from mac: [String: JSONValue]) -> Carried {
        var settings: [String: JSONValue] = [:]
        var skipped: [ClaudeSettingsSkip] = []
        for key in mac.keys.sorted() {
            guard let value = mac[key] else { continue }
            if macBoundKeys.contains(key) {
                skipped.append(ClaudeSettingsSkip(key: key, reason: .macProgram))
                continue
            }
            switch (key, value) {
            case ("env", .object(let variables)):
                settings[key] = .object(carried(env: variables, skipping: &skipped))
            case ("permissions", .object(let permissions)):
                settings[key] = .object(carried(permissions: permissions, skipping: &skipped))
            default:
                if namesMacPath(value) {
                    skipped.append(ClaudeSettingsSkip(key: key, reason: .macPath))
                } else {
                    settings[key] = value
                }
            }
        }
        return Carried(settings: settings, skipped: skipped)
    }

    /// The variables of `env` that go: neither a sign-in's nor naming a path of the Mac; a proxy's stays without a word,
    /// as Settings › Proxy says what each server gets.
    private static func carried(
        env variables: [String: JSONValue],
        skipping skipped: inout [ClaudeSettingsSkip]
    ) -> [String: JSONValue] {
        var kept: [String: JSONValue] = [:]
        for name in variables.keys.sorted() {
            guard let variable = variables[name], !proxyVariables.contains(name) else { continue }
            if machineVariables.contains(name) {
                skipped.append(ClaudeSettingsSkip(key: "env.\(name)", reason: .signIn))
            } else if namesMacPath(variable) {
                skipped.append(ClaudeSettingsSkip(key: "env.\(name)", reason: .macPath))
            } else {
                kept[name] = variable
            }
        }
        return kept
    }

    /// The entries of `permissions` that go: a list without its rules naming a path of the Mac, and any other entry
    /// that names none.
    private static func carried(
        permissions: [String: JSONValue],
        skipping skipped: inout [ClaudeSettingsSkip]
    ) -> [String: JSONValue] {
        var kept: [String: JSONValue] = [:]
        for name in permissions.keys.sorted() {
            guard let entry = permissions[name] else { continue }
            if permissionLists.contains(name), case .array(let items) = entry {
                let left = items.filter { !namesMacPath($0) }
                if left.count < items.count {
                    skipped.append(ClaudeSettingsSkip(key: "permissions.\(name)", reason: .macPath))
                }
                kept[name] = .array(left)
            } else if namesMacPath(entry) {
                skipped.append(ClaudeSettingsSkip(key: "permissions.\(name)", reason: .macPath))
            } else {
                kept[name] = entry
            }
        }
        return kept
    }

    /// The server's `settings.json` once the Mac's carried keys are in it.
    ///
    /// The carried keys replace the server's; a key carried before and no longer on the Mac leaves; every other
    /// key of the server, such as one its Claude Code wrote, stays.
    ///
    /// - Parameters:
    ///   - server: The top-level object of the server's file, empty when it has none.
    ///   - carried: What goes from the Mac now.
    ///   - before: The keys carried the last time.
    /// - Returns: The server's top-level object to write.
    package static func merged(
        _ server: [String: JSONValue],
        carrying carried: [String: JSONValue],
        carriedBefore before: Set<String>
    ) -> [String: JSONValue] {
        var merged = server.filter { !before.contains($0.key) }
        merged.merge(carried) { _, mac in mac }
        return merged
    }

    /// Whether a value holds a path of the Mac anywhere in it.
    static func namesMacPath(_ value: JSONValue) -> Bool {
        switch value {
        case .string(let text): macPathMarks.contains { text.contains($0) }
        case .array(let items): items.contains(where: namesMacPath)
        case .object(let members): members.values.contains(where: namesMacPath)
        case .null, .bool, .number: false
        }
    }
}

/// A part of the Mac's `settings.json` that does not go to a server.
package struct ClaudeSettingsSkip: Codable, Hashable, Sendable {
    /// Why it stays.
    package enum Reason: String, Codable, Hashable, Sendable {
        /// It runs a program of the Mac or names plugins installed there.
        case macProgram
        /// Its value names a path of the Mac.
        case macPath
        /// It signs in or names Claude Code's folders, which each machine has its own.
        case signIn
    }

    /// The key, `env.<name>` or `permissions.<name>` for a part of those.
    package var key: String
    package var reason: Reason

    package init(key: String, reason: Reason) {
        self.key = key
        self.reason = reason
    }
}
