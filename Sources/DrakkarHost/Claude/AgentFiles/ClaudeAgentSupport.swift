import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The files a machine's agents start with: the settings file of `--settings` with Drakkar's hooks, the status line
/// command it names, and as the machine's ``Profile`` has them, the settings of a clean start, the MCP config, the
/// worktree hooks and the `claude` shim of its shells with the proxy variables its runs without the settings take.
///
/// Written each time the machine's hook server starts listening: the port may have changed. Only the shim holds the
/// token; every other file reads it from the agent's environment (`DRAKKAR_TOKEN`). This Mac writes them through the
/// composition root into its data folder, a server's daemon into `machines/<key>/support/`.
package enum ClaudeAgentSupport {
    /// What a machine's agents get.
    package struct Profile: Sendable, Hashable {
        /// The status line a machine's agents run.
        package enum StatusLine: Sendable, Hashable {
            /// This Mac's, in the hooks folder: it reads the user's own command on every update.
            case mac
            /// A server's, beside the settings file: the user's own command there written in, or no line.
            case server(own: String?)
        }

        /// The status line.
        package var statusLine: StatusLine
        /// Drakkar's tools and the reports of workspaces: the MCP config, the wait of `Stop` for reports,
        /// `worktree.baseRef`, the rule for the tools, and the settings of a clean start.
        package var tools: Bool
        /// The worktree hooks, which read their input with `/usr/bin/plutil`.
        package var worktreeHooks: Bool
        /// The `claude` shim of the machine's shells; `nil` writes none.
        package var shim: Shim?
        /// Variables the settings files put over the user's: the proxy Drakkar sets, else the exceptions that keep the
        /// hooks out of the user's own; the shim's runs without the settings take them from a file.
        package var env: [String: String]

        package init(
            statusLine: StatusLine,
            tools: Bool,
            worktreeHooks: Bool,
            shim: Shim? = nil,
            env: [String: String] = [:]
        ) {
            self.statusLine = statusLine
            self.tools = tools
            self.worktreeHooks = worktreeHooks
            self.shim = shim
            self.env = env
        }

        /// This Mac's: everything, the shim as `setup` has it, and the proxy of `env`.
        package static func mac(_ setup: MacAgentSetup, env: [String: String] = [:]) -> Profile {
            Profile(
                statusLine: .mac,
                tools: true,
                worktreeHooks: true,
                shim: setup.shim.map { Shim(file: $0.file, fallbacks: $0.fallbacks, claude: $0.claude) },
                env: env
            )
        }

        /// A server's: Drakkar's tools and the status line, with the user's own `statusLine` command there, and the
        /// proxy of `env`; no worktree hooks and no shim.
        package static func server(own: String?, env: [String: String] = [:]) -> Profile {
            Profile(statusLine: .server(own: own), tools: true, worktreeHooks: false, env: env)
        }

        /// The permissions of the files: a server's are its own, 0600 as every file of its host; this Mac's what
        /// the umask gives, as the app always wrote them.
        var fileMode: mode_t? {
            if case .server = statusLine { return 0o600 }
            return nil
        }
    }

    /// The `claude` of a machine's shells.
    package struct Shim: Sendable, Hashable {
        /// Where the shim goes.
        package var file: URL
        /// The install folders' `claude` it tries when `claude` is not on `PATH`.
        package var fallbacks: [String]
        /// The program it runs whatever `PATH` holds, such as a scenario's stand-in; `nil` looks for the user's.
        package var claude: URL?

        package init(file: URL, fallbacks: [String], claude: URL? = nil) {
            self.file = file
            self.fallbacks = fallbacks
            self.claude = claude
        }
    }

    /// The files written.
    package struct Written: Sendable, Hashable {
        /// The file of `claude --settings`.
        package var settings: URL
        /// The settings of a clean start; `nil` when the profile has none or it was not written.
        package var cleanSettings: URL?
        /// The file of `claude --mcp-config`; `nil` when the profile has none or it was not written.
        package var mcpConfig: URL?
        /// What was left out, and why: the agents start without it.
        package var leftOut: [AgentFileFailure]
    }

    /// The settings file of `claude --settings`.
    package static let settingsName = HookSettings.fileName
    /// The status line command of a server.
    package static let statusLineName = StatusLineScript.fileName

    /// Writes the files of `profile` for `address` into `folder`, replacing those of an earlier start.
    ///
    /// Only the settings file is needed to start an agent: a script, the settings of a clean start, the MCP config
    /// or the shim that cannot be written is left out, and the settings name only what was written.
    ///
    /// - Parameters:
    ///   - address: The machine's hook server.
    ///   - profile: What the machine's agents get.
    ///   - folder: The folder of the agents' files.
    /// - Returns: The files written and what was left out.
    /// - Throws: ``AgentFileFailure`` when the settings file cannot be written.
    package static func write(
        for address: HookAddress,
        profile: Profile,
        in folder: URL
    ) throws(AgentFileFailure) -> Written {
        var leftOut: [AgentFileFailure] = []
        var worktreeHooks: WorktreeHooks.Paths?
        if profile.worktreeHooks {
            do {
                worktreeHooks = try WorktreeHooks.write(in: folder)
            } catch {
                leftOut.append(error)
            }
        }
        var statusLine: URL?
        do {
            statusLine = try writeStatusLine(profile.statusLine, in: folder)
        } catch {
            leftOut.append(error)
        }
        guard profile.tools else {
            // Only the status hooks: the settings of a clean start, under the settings' own name.
            let settings = folder.appending(path: HookSettings.fileName, directoryHint: .notDirectory)
            try AgentFileFailure.write(
                HookSettings.cleanJSON(for: address, statusLine: statusLine, env: profile.env),
                to: settings,
                mode: profile.env.isEmpty ? profile.fileMode : 0o600
            )
            return Written(settings: settings, leftOut: leftOut)
        }
        let settings = try HookSettings.write(
            for: address,
            in: folder,
            worktreeHooks: worktreeHooks,
            statusLine: statusLine,
            env: profile.env,
            mode: profile.fileMode
        )
        var written = Written(settings: settings, leftOut: leftOut)
        do {
            written.cleanSettings = try HookSettings.writeClean(
                for: address,
                in: folder,
                statusLine: statusLine,
                env: profile.env,
                mode: profile.fileMode
            )
        } catch {
            written.leftOut.append(error)
        }
        do {
            written.mcpConfig = try MCPConfig.write(for: address, in: folder)
        } catch {
            written.leftOut.append(error)
        }
        if let shim = profile.shim {
            // The shim's runs without the settings file take its proxy from beside it; without the file, none.
            let proxyFile = folder.appending(path: ClaudeShim.proxyFileName, directoryHint: .notDirectory)
            var shimProxy: URL?
            do {
                try ClaudeShim.writeProxy(profile.env, to: proxyFile)
                shimProxy = proxyFile
            } catch {
                written.leftOut.append(error)
            }
            do {
                try ClaudeShim(file: shim.file).write(
                    address: address,
                    settingsFile: settings,
                    mcpConfigFile: written.mcpConfig,
                    proxyFile: shimProxy,
                    fallbacks: shim.fallbacks,
                    claude: shim.claude
                )
            } catch {
                written.leftOut.append(error)
            }
        }
        return written
    }

    /// Writes a server's files into `support`.
    ///
    /// - Parameters:
    ///   - hookURL: Where the hooks post, `http://127.0.0.1:<port>/hook`; Drakkar's MCP server is its `/mcp`.
    ///   - support: The host's `support/` folder.
    ///   - user: The user's own Claude Code on the server, found as it finds itself: the `statusLine` command of its
    ///     `settings.json`, read when these files are written, runs under the prompt; without one the line prints
    ///     nothing.
    ///   - env: The variables the settings put over the project's and the user's: the proxy the client gave, else
    ///     the exceptions that keep the hooks out of any other (`ClaudeSetup.agentSettingsEnvironment()`).
    /// - Returns: The files written, the settings file for `--settings`, and what was left out, which the caller logs.
    /// - Throws: ``AgentFileFailure`` when the settings file cannot be written.
    package static func write(
        hookURL: String,
        in support: URL,
        user: ClaudeFolders,
        env: [String: String] = [:]
    ) throws(AgentFileFailure) -> Written {
        let own = (try? StoredFile.read(user.settings)).flatMap { $0 }.flatMap(Self.statusLineCommand(in:))
        // A server's files hold no token: its agents get it from their environment, which the host launches them with.
        let mcpURL = String(hookURL.dropLast(HookRoute.hook.rawValue.count)) + HookRoute.mcp.rawValue
        let address = HookAddress(hookURL: hookURL, mcpURL: mcpURL, token: "")
        return try write(for: address, profile: .server(own: own, env: env), in: support)
    }

    /// The `statusLine.command` of a Claude Code settings file, `nil` when it names none.
    static func statusLineCommand(in data: Data) -> String? {
        guard let settings = try? JSONDecoder().decode(JSONValue.self, from: data),
            let command = settings.value(atPath: "statusLine.command")?.stringValue, !command.isEmpty
        else { return nil }
        return command
    }

    /// Writes the status line of `kind` into `folder`.
    private static func writeStatusLine(
        _ kind: Profile.StatusLine,
        in folder: URL
    ) throws(AgentFileFailure) -> URL {
        switch kind {
        case .mac:
            return try StatusLineScript.write(in: folder)
        case .server(let own):
            let file = folder.appending(path: StatusLineScript.fileName, directoryHint: .notDirectory)
            try AgentFileFailure.write(Data(StatusLineScript.serverScript(own: own).utf8), to: file, mode: 0o700)
            return file
        }
    }
}

/// A file of the agents that could not be written.
package struct AgentFileFailure: Error, Sendable, Hashable {
    /// The file.
    package var path: String
    /// Why, in the C library's words.
    package var reason: String

    package init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }

    /// Writes `data` to `file` through a temporary file renamed over it, created with `mode`, so a script never
    /// exists with wider permissions; a `nil` mode leaves it the permissions the umask gives.
    static func write(_ data: Data, to file: URL, mode: mode_t?) throws(AgentFileFailure) {
        do {
            try StoredFile.write(data, to: file, mode: mode)
        } catch {
            throw AgentFileFailure(path: file.path(percentEncoded: false), reason: error.reason)
        }
    }
}

extension AgentFileFailure: UserFacingError {
    package var sentence: String { "\\(path): \\(reason)" }
}
