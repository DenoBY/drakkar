import DrakkarModel
import Foundation
import Testing

@Suite("Codex model provider")
struct CodexModelProviderTests {
    private static func provider(
        _ table: String,
        id: String = "gate",
        environment: [String: String] = [:]
    ) throws -> CodexModelProvider? {
        let text = #"{"model":"own","model_provider":"\#(id)","model_providers":{"\#(id)":\#(table)}}"#
        let config = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        return try CodexModelProvider(config: config, environment: environment, settingsFile: "~/c.toml")
    }

    @Test("Codex's own default provider and a choice of none are no provider to pass on")
    func none() throws {
        #expect(try Self.provider("{}", id: "openai") == nil)
        #expect(
            try CodexModelProvider(
                config: ["model": "own", "model_provider": .null],
                environment: [:],
                settingsFile: "~/c.toml"
            ) == nil
        )
    }

    @Test("A provider goes on whole, without the fields it does not set")
    func whole() throws {
        let azure = #"""
            {"name":"Azure","base_url":"https://x.openai.azure.com/openai","env_key":"AZURE_KEY","aws":null,
            "query_params":{"api-version":"2025-04-01-preview"},"stream_max_retries":2,"requires_openai_auth":false}
            """#
        let provider = try #require(try Self.provider(azure, environment: ["AZURE_KEY": "hush", "PATH": "/bin"]))
        #expect(
            provider.options == [
                "-c", #"model_provider="gate""#, "-c",
                #"model_providers={"gate"={"base_url"="https://x.openai.azure.com/openai","env_key"="AZURE_KEY","#
                    + #""name"="Azure","query_params"={"api-version"="2025-04-01-preview"},"#
                    + #""requires_openai_auth"=false,"stream_max_retries"=2}}"#,
            ]
        )
        #expect(provider.model == "own" && provider.variables == ["AZURE_KEY": "hush"])
        #expect(provider.hiddenVariables == ["AZURE_KEY"] && provider.tokenScript == nil)
    }

    private static func addressed(_ text: String) throws -> CodexModelProvider? {
        try CodexModelProvider(
            config: try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
            environment: [:],
            settingsFile: "~/c.toml"
        )
    }

    @Test("An address in place of OpenAI's goes on without a provider, and only where Codex uses it")
    func address() throws {
        let work = try #require(try Self.addressed(#"{"model":"own","openai_base_url":"https://work/v1"}"#))
        #expect(work.options == ["-c", #"openai_base_url="https://work/v1""#])
        #expect(work.model == "own" && work.hasOwnAddress && work.hiddenVariables.isEmpty)
        let backend = try Self.addressed(#"{"model_provider":"openai","chatgpt_base_url":"https://work/api/"}"#)
        #expect(
            backend?.options == ["-c", #"chatgpt_base_url="https://work/api/""#] && backend?.hasOwnAddress == false
        )
        let unused = try Self.addressed(#"{"model_provider":"ollama","openai_base_url":"https://me:hush@work"}"#)
        #expect(unused?.options == ["-c", #"model_provider="ollama""#])
        #expect(try Self.addressed(#"{"model":"own","openai_base_url":""}"#) == nil)
        for key in CodexModelProvider.addressKeys {
            let refusal = #expect(throws: AgentHeadlessRefusal.self) {
                try Self.addressed(#"{"\#(key)":"https://work/v1?key=hush"}"#)
            }
            #expect(refusal?.description.contains(" \(key)") == true && refusal?.description.contains("hush") == false)
            #expect(CodexUserConfig.mayChooseProvider(toml: "\(key) = \"https://work\""))
        }
        #expect(!CodexUserConfig.mayChooseProvider(toml: "model = \"own\""))
    }

    @Test("A provider built into Codex goes by its name, with the sign-in a run is not given")
    func builtIn() throws {
        #expect(try Self.provider("{}", id: "ollama")?.options == ["-c", #"model_provider="ollama""#])
        let bedrock = try Self.provider(
            #"{"name":"","aws":{"profile":"work","region":null}}"#,
            id: "amazon-bedrock",
            environment: ["AWS_SESSION_TOKEN": "hush"]
        )
        #expect(bedrock?.options.last?.contains(#""aws"={"profile"="work"}"#) == true)
        #expect(bedrock?.variables == ["AWS_SESSION_TOKEN": "hush"])
    }

    @Test(
        "A header written out gives way to the same one from a variable only when that is set",
        arguments: [true, false]
    )
    func headers(isSet: Bool) throws {
        let table = #"{"http_headers":{"x-key":"hush"},"env_http_headers":{"X-Key":"MINE"}}"#
        let provider = try #require(try Self.provider(table, environment: ["MINE": isSet ? "own" : " "]))
        let headers = isSet ? #"{"X-Key"="MINE"}"# : #"{"x-key"="DRAKKAR_PROVIDER_HEADER_0"}"#
        #expect(provider.options.last?.contains("\"env_http_headers\"=\(headers)") == true)
        #expect(provider.variables["DRAKKAR_PROVIDER_HEADER_0"] == (isSet ? nil : "hush"))
    }

    @Test("A command that prints the token runs from a script, its arguments on no command line")
    func tokenCommand() throws {
        let table = #"{"auth":{"command":"get token","args":["--key","hu'sh"],"timeout_ms":5000,"cwd":"/"}}"#
        var provider = try #require(try Self.provider(table))
        #expect(provider.tokenScript == "#!/bin/sh\nexec 'get token' --key 'hu'\\''sh'\n")
        provider.takeToken(from: "/run/token")
        #expect(
            provider.options.last == #"model_providers={"gate"={"auth"={"command"="/run/token","timeout_ms"=5000}}}"#
        )
    }

    @Test(
        "A provider that can't go on without a secret on the command line, or not at all yet, is refused by name",
        arguments: [
            (#"{"query_params":{"code":"hush"}}"#, "query_params.code"),
            (#"{"query_params":{"subscription-key":"hush"}}"#, "query_params.subscription-key"),
            (#"{"query_params":{"x":"hush4hush4hush4hush4hush4"}}"#, "query_params.x"),
            (#"{"base_url":"https://me:hush@gate/v1"}"#, "base_url"),
            (#"{"base_url":"https://gate/v1?key=hush"}"#, "base_url"),
            (#"{"gateway_oauth":{"client_id":"hush"}}"#, "gateway_oauth"),
            (#"{"aws":{"credential_export":{"command":"hush"}}}"#, "aws.credential_export"),
            (#"{"later":"hush"}"#, "later"),
        ]
    )
    func refused(table: String, place: String) {
        let refusal = #expect(throws: AgentHeadlessRefusal.self) { try Self.provider(table) }
        #expect(refusal?.description.contains(" \(place)") == true)
        #expect(refusal?.description.contains("hush") == false)
    }

    @Test("A provider's own refusal is told in its words, not as OpenAI's")
    func failure() {
        let words = "unexpected status 401 Unauthorized"
        #expect(CodexRunFailure(words) == .notSignedIn)
        #expect(CodexRunFailure(words, hasOwnProvider: true) == nil)
        #expect(CodexRunFailure("no rollout found", hasOwnProvider: true) == .sessionGone)
    }
}
