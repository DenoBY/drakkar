/// A path an agent's hook server answers, on the Mac and on a server alike.
package enum HookRoute: String, Sendable, Hashable, CaseIterable {
    /// A hook's input.
    case hook = "/hook"
    /// A status line's input.
    case statusLine = "/statusline"
    /// A message of an agent to Drakkar's MCP server, its tools.
    case mcp = "/mcp"
    /// The check of a flow line, asked by a session that started before agents ran the checks themselves.
    case flow = "/flow"
    /// An agent's copy its `worktree-create` hook made, for the files of its workspace: no hook of the agent.
    case copy = "/copy"
    /// The wait of an agent's end of turn for reports of the workspaces it created: no hook of the agent either.
    case reports = "/reports"
    case ask = "/ask"
    /// The plain secrets of the agent a shell's `claude` starts, asked by the `claude` shim.
    case env = "/env"

    /// The routes of a machine that gives its shells the `claude` shim: all of them.
    package static let withShim = Set(allCases)
    /// The routes of a machine that writes no `claude` shim, so nothing on it asks for ``env``.
    package static let withoutShim = withShim.subtracting([.env])

    /// The route of a request target, the query left out; `nil` for any other path.
    package init?(target: String) {
        self.init(rawValue: String(target.prefix { $0 != "?" }))
    }

    package func url(besideHookURL hookURL: String) -> String {
        let hook = Self.hook.rawValue
        return (hookURL.hasSuffix(hook) ? String(hookURL.dropLast(hook.count)) : hookURL) + rawValue
    }

    /// The pool a request on this route holds a slot of once its head is admitted.
    package var pool: HookPool {
        switch self {
        case .hook, .statusLine, .env, .flow: .general
        case .mcp: .tools
        case .copy: .long
        case .reports: .reportWaits
        case .ask: .askWaits
        }
    }
}

/// A pool of connection slots of a hook server, each apart from the others: requests that last minutes or hours never
/// take the slots the status hooks need.
package enum HookPool: Sendable, Hashable, CaseIterable {
    /// Hooks, status lines, the shim's secrets, and every connection whose head is not read yet.
    case general
    /// Calls of Drakkar's MCP tools, which creating a workspace or a command over SSH keeps for minutes.
    case tools
    /// Copies into an agent's copy, which take up to minutes.
    case long
    /// Waits for workspace reports, which last hours.
    case reportWaits
    case askWaits
}
