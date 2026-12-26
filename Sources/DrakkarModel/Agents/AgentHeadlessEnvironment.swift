package struct AgentHeadlessEnvironment: Sendable {
    package var sessions: [SessionVariables]
    package var surroundingSession: Set<String>
    package var isSignIn: @Sendable (String) -> Bool

    package init(
        sessions: [SessionVariables],
        surroundingSession: Set<String> = [],
        isSignIn: @escaping @Sendable (String) -> Bool
    ) {
        self.sessions = sessions
        self.surroundingSession = surroundingSession
        self.isSignIn = isSignIn
    }

    /// Loopback skips the proxy, as it does in panes: servers often listen there.
    package func variables(_ environment: [String: String], settings: [String: String] = [:]) -> [String: String] {
        var variables = SessionVariables.cleaned(environment, sessions: sessions).filter { !isLeftOut($0.key) }
        variables.merge(settings) { _, fromSettings in fromSettings }
        let noProxy = NoProxy.adding(NoProxy.loopbackHosts, to: [variables["NO_PROXY"], variables["no_proxy"]])
        variables["NO_PROXY"] = noProxy
        variables["no_proxy"] = noProxy
        return variables
    }

    package func variables(of request: AgentHeadlessRequest, settings: [String: String] = [:]) -> [String: String] {
        // The secrets the user turned on for it go in as they are, a name that reads as a secret too.
        let secrets = request.secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
        return variables(request.environment, settings: settings)
            .merging(secrets) { _, secret in secret }
            .merging(request.marks) { _, mark in mark }
    }

    private func isLeftOut(_ name: String) -> Bool {
        name.hasPrefix("DRAKKAR_") || surroundingSession.contains(name) || AppProcessVariables.contains(name)
            || (!isSignIn(name) && SecretVariableName.matches(name))
    }
}
