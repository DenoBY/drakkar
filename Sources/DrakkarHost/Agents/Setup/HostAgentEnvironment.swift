import DrakkarModel

/// The environment of an agent a server's host runs, built from nothing: a variable of the server's shell, such as an
/// API key in `~/.bashrc`, must not change how the agents sign in or pay.
package enum HostAgentEnvironment {
    /// What `PATH` the programs get: the system's folders; the agents add Drakkar's own in front.
    static let systemPath = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    /// The variables every agent gets, `own` among them.
    ///
    /// - Parameters:
    ///   - home: The agents' `HOME`.
    ///   - proxy: The proxy variables to pass (``HostAgentProxy``).
    ///   - language: `LANG` of the host, `C.UTF-8` when it has none.
    ///   - own: What the agent of a kind needs besides.
    /// - Returns: The whole environment of the agents.
    package static func variables(
        home: String,
        proxy: [String: String],
        language: String?,
        own: [String: String]
    ) -> [String: String] {
        var variables = proxy
        variables["HOME"] = home
        variables["PATH"] = systemPath
        variables["LANG"] = language ?? "C.UTF-8"
        variables.merge(own) { _, own in own }
        // Drakkar's hooks go to 127.0.0.1: a proxy must not take them.
        for name in ["NO_PROXY", "no_proxy"] {
            if let given = variables[name] {
                variables[name] = NoProxy.adding(NoProxy.loopbackHosts, to: [given])
            }
        }
        if variables["NO_PROXY"] == nil {
            variables["NO_PROXY"] = NoProxy.loopbackHosts.joined(separator: ",")
        }
        return variables
    }
}
