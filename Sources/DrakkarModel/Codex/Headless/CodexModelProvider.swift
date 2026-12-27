#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Every user of the machine can read a command line: secrets go into variables that commands do not see, and a
/// provider with one that Codex takes only from its settings is refused.
package struct CodexModelProvider: Sendable, Hashable {
    private static let builtIn = "openai"
    private static let onlyForLimitsOnScreen = "usage_url"
    private static let secretParameters: Set<String> = ["CODE", "SIG", "SIGNATURE"]
    private static let bedrock: Set<String> = ["amazon-bedrock", "amazon-bedrock-runtime"]
    private static func signInVariables(ofBuiltIn id: String) -> [String] {
        if bedrock.contains(id) {
            return [
                "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN", "AWS_BEARER_TOKEN_BEDROCK",
                "AWS_SHARED_CREDENTIALS_FILE",
            ]
        }
        return id == "gcp" ? ["GOOGLE_APPLICATION_CREDENTIALS"] : []
    }

    package static let addressKeys = ["openai_base_url", "chatgpt_base_url"]

    package let model: String?
    package private(set) var variables: [String: String] = [:]
    package private(set) var hiddenVariables: [String]
    package private(set) var tokenScript: String?
    private let id: String?
    private let settingsFile: String
    private var addresses: [String: String] = [:]
    private var settings: [String: JSONValue] = [:]

    package init?(
        config: JSONValue,
        environment: [String: String],
        settingsFile: String
    ) throws(AgentHeadlessRefusal) {
        self.settingsFile = settingsFile
        id = Self.chosen(in: config)
        model = config["model"]?.stringValue
        hiddenVariables = Self.variables(namedIn: config)
        for name in hiddenVariables { variables[name] = environment[name] }
        try takeAddresses(from: config)
        guard let id else {
            if addresses.isEmpty { return nil }
            return
        }
        let table = Self.table(of: id, in: config)
        for (field, value) in table.sorted(by: { $0.key < $1.key }) { try take(field, value) }
        if let headers = table["http_headers"]?.objectValue { try takeHeaders(headers) }
        if settings["env_key"] == nil, let token = table["experimental_bearer_token"]?.stringValue {
            settings["env_key"] = .string(hide(token, as: "KEY"))
        }
    }

    package static func isChosen(in config: JSONValue) -> Bool {
        chosen(in: config) != nil || addressKeys.contains { config[$0]?.stringValue?.isEmpty == false }
    }

    package static func variables(namedIn config: JSONValue) -> [String] {
        guard let id = chosen(in: config) else { return [] }
        let table = table(of: id, in: config)
        let headers = table["env_http_headers"]?.objectValue ?? [:]
        let named = ([table["env_key"]] + headers.sorted { $0.key < $1.key }.map(\.value)).compactMap {
            $0?.stringValue
        }
        return named + signInVariables(ofBuiltIn: id)
    }

    package var hasOwnAddress: Bool { id != nil || addresses["openai_base_url"] != nil }

    package var options: [String] {
        let addressed = addresses.sorted { $0.key < $1.key }
            .flatMap { CodexConfig.option($0.key, CodexConfig.text($0.value)) }
        guard let id else { return addressed }
        let chosen = addressed + CodexConfig.option("model_provider", CodexConfig.text(id))
        guard !settings.isEmpty else { return chosen }
        return chosen
            + CodexConfig.option("model_providers", "{\(CodexConfig.text(id))=\(CodexConfig.value(.object(settings)))}")
    }

    package mutating func takeToken(from script: String) {
        guard var auth = settings["auth"]?.objectValue else { return }
        auth["command"] = .string(script)
        settings["auth"] = .object(auth)
    }

    private static func chosen(in config: JSONValue) -> String? {
        config["model_provider"]?.stringValue.flatMap { $0 == builtIn ? nil : $0 }
    }

    private static func table(of id: String, in config: JSONValue) -> [String: JSONValue] {
        (config["model_providers"]?[id]?.objectValue ?? [:]).filter { !$0.value.isNull }
    }

    private mutating func takeAddresses(from config: JSONValue) throws(AgentHeadlessRefusal) {
        let onlyForBuiltIn = "openai_base_url"
        for key in Self.addressKeys where key != onlyForBuiltIn || id == nil {
            guard let url = config[key]?.stringValue, !url.isEmpty else { continue }
            guard !Self.holdsSecret(url: url) else { throw secret(in: key) }
            addresses[key] = url
        }
    }

    private mutating func take(_ field: String, _ value: JSONValue) throws(AgentHeadlessRefusal) {
        switch field {
        case "name", "wire_api", "capabilities", "env_key", "env_key_instructions", "env_http_headers", "project_id",
            "location", "credential_file", "request_max_retries", "stream_max_retries", "stream_idle_timeout_ms",
            "websocket_connect_timeout_ms", "requires_openai_auth", "supports_websockets",
            "supports_standalone_web_search":
            settings[field] = value
        case "base_url", "model_catalog_url":
            guard !Self.holdsSecret(url: value.stringValue ?? "") else { throw secret(in: field) }
            settings[field] = value
        case "query_params":
            for (name, value) in value.objectValue ?? [:]
            where Self.isSecret(parameter: name, value.stringValue ?? "") {
                throw secret(in: "\(field).\(name)")
            }
            settings[field] = value
        case "auth": takeAuth(value.objectValue ?? [:])
        case "aws":
            let set = (value.objectValue ?? [:]).filter { !$0.value.isNull }
            if let unknown = set.keys.sorted().first(where: { !["profile", "region"].contains($0) }) {
                throw notCarried("\(field).\(unknown)")
            }
            settings[field] = value
        case Self.onlyForLimitsOnScreen, "http_headers", "experimental_bearer_token": break
        default: throw notCarried(field)
        }
    }

    /// Codex lets a header from a variable win over the same one written out, unless that variable is empty.
    private mutating func takeHeaders(_ written: [String: JSONValue]) throws(AgentHeadlessRefusal) {
        guard !written.isEmpty else { return }
        guard !Self.bedrock.contains(id ?? "") else { throw notCarried("http_headers") }
        var named = settings["env_http_headers"]?.objectValue ?? [:]
        for (index, header) in written.sorted(by: { $0.key < $1.key }).enumerated() {
            guard let value = header.value.stringValue else { continue }
            let same = named.filter { $0.key.lowercased() == header.key.lowercased() }
            let isSet = same.values.contains { name in
                variables[name.stringValue ?? ""]?.contains { !$0.isWhitespace } == true
            }
            guard !isSet else { continue }
            for name in same.keys { named[name] = nil }
            named[header.key] = .string(hide(value, as: "HEADER_\(index)"))
        }
        settings["env_http_headers"] = .object(named)
    }

    private mutating func takeAuth(_ auth: [String: JSONValue]) {
        let words = [auth["command"]?.stringValue ?? ""] + (auth["args"]?.arrayValue ?? []).compactMap(\.stringValue)
        tokenScript = "#!/bin/sh\nexec \(words.map(ShellQuote.word).joined(separator: " "))\n"
        // Codex tells the folder its server was asked in for one the user did not name.
        settings["auth"] = .object(auth.filter { $0.key != "args" && !($0.key == "cwd" && $0.value == "/") })
    }

    private mutating func hide(_ secret: String, as name: String) -> String {
        let variable = "DRAKKAR_PROVIDER_\(name)"
        variables[variable] = secret
        hiddenVariables.append(variable)
        return variable
    }

    private static func holdsSecret(url: String) -> Bool {
        guard let parts = URLComponents(string: url) else { return url.contains { $0 == "@" || $0 == "?" } }
        return parts.user != nil || parts.password != nil
            || (parts.queryItems ?? []).contains { isSecret(parameter: $0.name, $0.value ?? "") }
    }

    private static func isSecret(parameter name: String, _ value: String) -> Bool {
        SecretLook.isName(name) || secretParameters.contains(name.uppercased()) || SecretLook.isToken(value)
    }

    private func secret(in place: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(
            cause: .unusableValue,
            description:
                "Your Codex model provider \(id ?? Self.builtIn) keeps a secret in \(place). Without a terminal Codex takes it "
                + "only on its command line, where other programs could read it, so Drakkar didn't start it. Use a "
                + "Codex tab, or a provider in \(settingsFile) with the secret in env_key or env_http_headers."
        )
    }

    private func notCarried(_ place: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(
            cause: .unusableValue,
            description:
                "Your Codex model provider \(id ?? Self.builtIn) uses \(place), which Drakkar can't pass on to Codex without a "
                + "terminal yet. Use a Codex tab, or choose another provider in \(settingsFile)."
        )
    }
}
