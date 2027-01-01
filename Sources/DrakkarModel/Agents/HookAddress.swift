/// Where an agent's hooks and tools reach Drakkar on its machine, as the files the agent starts with name it.
package struct HookAddress: Sendable, Hashable {
    /// `http://127.0.0.1:<port>/hook`: the hooks post here, the other routes are its siblings.
    package var hookURL: String
    /// `http://127.0.0.1:<port>/mcp`: Drakkar's MCP server.
    package var mcpURL: String
    /// The hook server's token; only the `claude` shim holds it, every other file reads it from the agent's
    /// environment.
    package var token: String

    package init(hookURL: String, mcpURL: String, token: String) {
        self.hookURL = hookURL
        self.mcpURL = mcpURL
        self.token = token
    }

    /// Seconds an agent's `Stop` waits in the background for the reports of the workspaces it created and
    /// messages of other agents; by then Drakkar answers with none, and they wait for the next `Stop`.
    package static let reportWaitSeconds = 86_400

    package static let askWaitSeconds = 86_400
}

/// The variables of Drakkar's shell integration in a pane's shell.
package enum ShellVariables {
    /// Id of the pane a shell runs in.
    package static let paneID = "DRAKKAR_PANE_ID"
    /// Folders a shell's `claude` gets with `--add-dir`, one per line.
    package static let addDirs = "DRAKKAR_ADD_DIRS"
    /// The project's folder with links to the flow plugins a shell's `claude` gets, one `--plugin-dir` each.
    package static let flowPlugins = "DRAKKAR_FLOW_PLUGINS"
    /// The shims a command already went through, so a shim never runs itself.
    package static let visitedShims = "DRAKKAR_SHIMS"
}

/// Quoting for POSIX shells.
package enum ShellQuote {
    /// The characters a word may hold unquoted.
    private static let safe = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:@%+,".unicodeScalars
    )

    /// `word` as one shell word: unchanged when it is safe, single-quoted otherwise.
    ///
    /// A leading `=` is quoted too: zsh expands `=name` to the program's path, tcsh `=1` to a folder of its stack.
    package static func word(_ word: String) -> String {
        if !word.isEmpty, !word.hasPrefix("="), word.unicodeScalars.allSatisfy(safe.contains) {
            return word
        }
        return quoted(word)
    }

    /// `word` in single quotes whatever it holds, each `'` inside written as `'\''`.
    package static func quoted(_ word: String) -> String {
        // swiftlint:disable:next shell_quote_by_hand - a word inside a hook's shell line, with its own quotes
        "'" + word.replacing("'", with: #"'\''"#) + "'"
    }
}
