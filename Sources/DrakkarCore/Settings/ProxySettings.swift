import DrakkarModel
import Foundation

/// This Mac's proxy for its agents as Settings › Proxy keeps it; the password is in Keychain.
package struct MacProxySetting: Codable, Hashable, Sendable {
    package var mode: MacProxyMode
    package var fields: AgentProxyFields
    /// Whether the fields came from the agent's settings file (``AgentProgram/settingsFile``) on the first start and the
    /// user changed nothing since: the page says so under the mode.
    package var imported: Bool

    package init(mode: MacProxyMode = .none, fields: AgentProxyFields = AgentProxyFields(), imported: Bool = false) {
        self.mode = mode
        self.fields = fields
        self.imported = imported
    }

    /// Decodes what any Drakkar wrote: a missing or unknown value is the default.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        if let mode = try? values.decodeIfPresent(MacProxyMode.self, forKey: .mode) { self.mode = mode }
        if let fields = try? values.decodeIfPresent(AgentProxyFields.self, forKey: .fields) { self.fields = fields }
        imported = (try? values.decodeIfPresent(Bool.self, forKey: .imported)) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case mode, fields, imported
    }
}

/// A server's proxy for its agents as Settings › Proxy keeps it, in the machine list; the password is in Keychain.
package struct ServerProxySetting: Codable, Hashable, Sendable {
    package var mode: ServerProxyMode
    /// The fields of its Custom; kept while another mode is chosen.
    package var fields: AgentProxyFields
    /// The Keychain account of its Custom's password, made with the first one: a rename keeps it.
    package var passwordKey: String?

    package init(
        mode: ServerProxyMode = .same,
        fields: AgentProxyFields = AgentProxyFields(),
        passwordKey: String? = nil
    ) {
        self.mode = mode
        self.fields = fields
        self.passwordKey = passwordKey
    }

    /// Decodes what any Drakkar wrote: a missing or unknown value is the default.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        if let mode = try? values.decodeIfPresent(ServerProxyMode.self, forKey: .mode) { self.mode = mode }
        if let fields = try? values.decodeIfPresent(AgentProxyFields.self, forKey: .fields) { self.fields = fields }
        passwordKey = try? values.decodeIfPresent(String.self, forKey: .passwordKey)
    }

    private enum CodingKeys: String, CodingKey {
        case mode, fields, passwordKey
    }
}
