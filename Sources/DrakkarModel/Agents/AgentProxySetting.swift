#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What This Mac's agents start with.
package enum MacProxyMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// Drakkar sets no proxy: agents start with their own settings and environment.
    case none
    /// The proxy typed in Settings › Proxy; it overrides the one in the agents' own settings.
    case custom
}

/// What a server's agents start with.
package enum ServerProxyMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// What This Mac has: its Custom, else the proxy in its agent's own settings, else none.
    case same
    /// The proxy typed for this server.
    case custom
    /// Drakkar sets no proxy there: agents start with the server's own environment.
    case none
}

/// The fields of a proxy as Drakkar keeps them in its settings: everything but the password, which is in Keychain.
package struct AgentProxyFields: Codable, Hashable, Sendable {
    package var address: String
    package var user: String
    package var bypass: String

    package init(address: String = "", user: String = "", bypass: String = "") {
        self.address = address
        self.user = user
        self.bypass = bypass
    }

    /// The fields of `proxy`.
    package init(_ proxy: AgentProxy) {
        self.init(address: proxy.address, user: proxy.user, bypass: proxy.bypass)
    }

    /// The proxy of these fields with `password`.
    package func proxy(password: String) -> AgentProxy {
        AgentProxy(address: address, user: user, password: password, bypass: bypass)
    }

    /// Decodes fields a newer or older Drakkar wrote: a missing one is empty.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        address = (try? values.decodeIfPresent(String.self, forKey: .address)) ?? ""
        user = (try? values.decodeIfPresent(String.self, forKey: .user)) ?? ""
        bypass = (try? values.decodeIfPresent(String.self, forKey: .bypass)) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case address, user, bypass
    }
}

/// Where the proxy a server's agents get comes from, as Settings › Proxy and Machines tell it.
package enum AgentProxySource: Hashable, Sendable {
    /// Same as This Mac, whose Custom it is.
    case macCustom
    /// Same as This Mac, whose agent's own settings have it while This Mac is on None.
    case agentSettings(AgentKind)
    /// The server's own Custom.
    case serverCustom
    /// Drakkar sets none.
    case none
}

package struct AgentOwnProxy: Hashable, Sendable {
    package var agent: AgentKind
    package var proxy: AgentProxy

    package init(agent: AgentKind, proxy: AgentProxy) {
        self.agent = agent
        self.proxy = proxy
    }
}

/// The proxy Drakkar gives a machine's agents and where it comes from.
package struct ResolvedAgentProxy: Hashable, Sendable {
    /// The proxy; `nil` when Drakkar sets none.
    package var proxy: AgentProxy?
    package var source: AgentProxySource

    package init(proxy: AgentProxy?, source: AgentProxySource) {
        self.proxy = proxy
        self.source = source
    }

    /// None from Drakkar.
    package static let none = ResolvedAgentProxy(proxy: nil, source: .none)
}

/// Which proxy each machine's agents get.
package enum AgentProxyResolution {
    /// The proxy This Mac's agents start with: its Custom when its address can be used, else none, and their own
    /// settings decide.
    ///
    /// - Parameters:
    ///   - mode: This Mac's mode.
    ///   - custom: Its Custom proxy, the password in.
    /// - Returns: The proxy, `nil` for none.
    package static func mac(mode: MacProxyMode, custom: AgentProxy) -> AgentProxy? {
        guard mode == .custom, custom.problem == nil else { return nil }
        return custom
    }

    /// The proxy a server's agents start with.
    ///
    /// Same as This Mac gives This Mac's Custom; with This Mac on None, the HTTP or HTTPS proxy of its agent's own
    /// settings, which its agents use there; else none. A Custom whose address can't be used gives none.
    ///
    /// - Parameters:
    ///   - mode: The server's mode.
    ///   - custom: The server's Custom proxy, the password in.
    ///   - macMode: This Mac's mode.
    ///   - macCustom: This Mac's Custom proxy, the password in.
    ///   - agentSettings: The proxy of This Mac's agent's own settings, `nil` without one.
    /// - Returns: The proxy and where it comes from.
    package static func server(
        mode: ServerProxyMode,
        custom: AgentProxy,
        macMode: MacProxyMode,
        macCustom: AgentProxy,
        agentSettings: AgentOwnProxy?
    ) -> ResolvedAgentProxy {
        switch mode {
        case .none:
            return .none
        case .custom:
            return ResolvedAgentProxy(proxy: custom.problem == nil ? custom : nil, source: .serverCustom)
        case .same:
            switch macMode {
            case .custom:
                guard let proxy = mac(mode: macMode, custom: macCustom) else { return .none }
                return ResolvedAgentProxy(proxy: proxy, source: .macCustom)
            case .none:
                guard let agentSettings, agentSettings.proxy.problem == nil else { return .none }
                return ResolvedAgentProxy(proxy: agentSettings.proxy, source: .agentSettings(agentSettings.agent))
            }
        }
    }
}
