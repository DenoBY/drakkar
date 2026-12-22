import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState

@MainActor
private final class HeldTests {
    private(set) var tried: [ConnectionsStore.Draft] = []
    private var gates: [Latch] = []
    private var answers: [ConnectionsStore.DraftResult] = []

    func run(_ draft: ConnectionsStore.Draft) async -> ConnectionsStore.DraftResult {
        let index = tried.count
        tried.append(draft)
        // The form's cancel does not end the wait: the server answers late, and the form must drop the answer.
        gates.append(Latch(endsOnCancellation: false))
        answers.append(ConnectionsStore.DraftResult(state: .running))
        await gates[index].wait()
        return answers[index]
    }

    func answer(_ index: Int, _ result: ConnectionsStore.DraftResult) {
        answers[index] = result
        gates[index].open()
    }

    var servers: [SSHServer] {
        tried.compactMap { if case .ssh(let server, _, _) = $0 { server } else { nil } }
    }
}

@MainActor
private final class TrustSpy {
    var refusal: String?
    private(set) var trusted: [String] = []

    func trust(_ key: SSHHostKey, _ server: SSHServer) -> String? {
        trusted.append("\(key.fingerprint) \(server.host)")
        return refusal
    }
}

@MainActor
@Suite("What Add connection and Change key decide", .hangGuard)
struct ConnectionAddFormTests {
    private static let passed = ConnectionsStore.DraftResult(state: .passed(.connected(seconds: 0.4)))
    private static let failed = ConnectionsStore.DraftResult(
        state: .failed(ConnectionFailure(.keyNotAccepted, detail: "The server refused the key."))
    )
    private static let twoServers = """
        {"mcpServers": {
          "chats": {"url": "https://c/mcp", "headers": {"A": "${K}"}},
          "logs": {"command": "npx", "args": ["logs"]}
        }}
        """

    private static func form(
        _ draft: ConnectionAddDraft,
        changesKeyOf connection: String? = nil,
        naming: ConnectionNaming = ConnectionNaming(),
        tests: HeldTests = HeldTests(),
        trust: TrustSpy = TrustSpy()
    ) -> ConnectionAddForm {
        ConnectionAddForm(
            draft: draft,
            changesKeyOf: connection,
            naming: { naming },
            test: { await tests.run($0) },
            trust: { trust.trust($0, $1) }
        )
    }

    private static func ssh(key: ConnectionKeyChoice? = .file("~/.ssh/id_rsa")) -> ConnectionAddDraft {
        ConnectionAddDraft(mode: .ssh, name: "prod logs", host: " example.com ", user: " deploy ", key: key)
    }

    private static func typing(
        in form: ConnectionAddForm,
        _ change: (inout ConnectionAddForm.Texts) -> Void
    ) {
        var texts = form.texts
        change(&texts)
        form.type(texts)
    }

    // MARK: - Fields

    @Test("An SSH host is added once Name, Host, User, a number in Port and a key are there, each trimmed")
    func sshFields() {
        let form = Self.form(Self.ssh())
        #expect(form.canConfirm)
        let input = form.input
        #expect(input.name == "prod logs" && input.host == "example.com" && input.user == "deploy")
        #expect(input.port == 22 && input.key == .file("~/.ssh/id_rsa"))

        for empty in [\ConnectionAddForm.Texts.serverName, \.host, \.user, \.port] {
            let was = form.texts
            Self.typing(in: form) { $0[keyPath: empty] = "  " }
            #expect(!form.canConfirm)
            form.type(was)
            #expect(form.canConfirm)
        }
        Self.typing(in: form) { $0.port = "ssh" }
        #expect(!form.canConfirm)
        Self.typing(in: form) { $0.port = " 2222 " }
        #expect(form.canConfirm && form.input.port == 2222)
    }

    @Test("An SSH host waits for its key: none chosen, a pasted one still empty, a file that asks for a passphrase")
    func sshKey() {
        let form = Self.form(Self.ssh(key: nil))
        #expect(!form.canConfirm && !form.showsPassphrase)

        form.pick(key: .pasted)
        #expect(!form.canConfirm && form.showsPassphrase && form.isMultiLine)
        Self.typing(in: form) { $0.keyText = "-----BEGIN OPENSSH PRIVATE KEY-----" }
        #expect(form.canConfirm)

        form.use(keys: [SSHKeyFile(relativePath: "locked", isEncrypted: true)])
        form.pick(key: .file("~/.ssh/locked"))
        #expect(!form.canConfirm && form.showsPassphrase && !form.isMultiLine)
        Self.typing(in: form) { $0.passphrase = "open" }
        #expect(form.canConfirm && form.input.passphrase == "open")
    }

    @Test("A name that is taken, or that can't be an env name, keeps the form from adding and says why")
    func nameProblems() {
        let taken = ConnectionNaming(connections: [
            Connection(name: "prod-logs", kind: .secret), Connection(name: "TOKEN", kind: .secret),
        ])
        let host = Self.form(Self.ssh(), naming: taken)
        #expect(!host.canConfirm)
        #expect(host.problem?.message == "Couldn’t add: there is already a connection named prod-logs")
        #expect(host.problem?.fix == "Use another name.")

        let secret = Self.form(ConnectionAddDraft(mode: .secret, name: "two words", value: "v"), naming: taken)
        #expect(!secret.canConfirm)
        #expect(secret.problem?.fix == "Use letters, digits and _.")
        Self.typing(in: secret) { $0.secretName = "TOKEN" }
        #expect(!secret.canConfirm && secret.problem != nil)
        Self.typing(in: secret) { $0.secretName = " API_KEY " }
        #expect(secret.canConfirm && secret.problem == nil && secret.input.name == "API_KEY")
    }

    @Test("A secret needs its name and its value; it has no test and no environment")
    func secretFields() {
        let form = Self.form(ConnectionAddDraft(mode: .secret, name: "TOKEN", value: "v1"))
        #expect(form.canConfirm && !form.showsTestRow && !form.showsEnvironment && !form.isTestReady)
        form.pick(environment: .production)
        #expect(form.input.environment == nil && form.input.value == "v1")
        Self.typing(in: form) { $0.value = " " }
        #expect(!form.canConfirm)
        Self.typing(in: form) {
            $0.value = "v1"
            $0.secretName = ""
        }
        #expect(!form.canConfirm)
    }

    @Test("JSON adds its servers once each secret they name has a value; JSON that does not read says why")
    func mcpFields() {
        let form = Self.form(ConnectionAddDraft())
        #expect(!form.canConfirm && form.problem == nil && form.buttonTitle == "Add" && form.isMultiLine)

        Self.typing(in: form) { $0.config = "{" }
        #expect(!form.canConfirm && form.problem?.message.hasPrefix("Not valid JSON") == true)

        Self.typing(in: form) { $0.config = Self.twoServers }
        #expect(form.foundServers.map(\.name) == ["chats", "logs"] && form.wantedSecrets == ["K"])
        #expect(!form.canConfirm && form.buttonTitle == "Add 2" && form.problem == nil)
        Self.typing(in: form) { $0.secretValues = ["K": "  "] }
        #expect(!form.canConfirm)
        Self.typing(in: form) { $0.secretValues = ["K": "key"] }
        #expect(form.canConfirm)
        #expect(form.input.servers.map(\.name) == ["chats", "logs"] && form.input.secretValues == ["K": "key"])
    }

    @Test("The value of a secret the JSON no longer names, or of another kind's form, does not come back with it")
    func goneSecrets() {
        let form = Self.form(ConnectionAddDraft(text: Self.twoServers))
        Self.typing(in: form) { $0.secretValues = ["K": "key"] }

        form.pick(mode: .ssh)
        #expect(form.texts.secretValues.isEmpty && form.wantedSecrets.isEmpty)
        form.pick(mode: .mcp)
        #expect(!form.canConfirm && form.input.secretValues == ["K": ""])

        Self.typing(in: form) { $0.secretValues = ["K": "key"] }
        Self.typing(in: form) { $0.config = #"{"mcpServers": {"logs": {"command": "npx"}}}"# }
        #expect(form.texts.secretValues.isEmpty && form.canConfirm)
    }

    @Test("Change key saves by the key alone, with no kinds, test or environment")
    func changeKey() {
        let form = Self.form(ConnectionAddDraft(mode: .ssh), changesKeyOf: "db")
        #expect(form.buttonTitle == "Save" && !form.showsTestRow && !form.showsEnvironment && form.showsKeyFields)
        #expect(!form.canConfirm)
        form.use(keys: [SSHKeyFile(relativePath: "id_rsa", isEncrypted: false)])
        #expect(form.canConfirm && form.input.key == .file("~/.ssh/id_rsa"))

        form.show(saveProblem: "Keychain is locked.")
        #expect(form.problem == .init(message: "Keychain is locked.", fix: "The key stays as it was."))
    }

    @Test("The keys found choose id_ed25519, else the first, else a pasted key; a key already chosen stays")
    func firstKey() {
        let files = ["work/deploy", "id_ed25519"].map { SSHKeyFile(relativePath: $0, isEncrypted: false) }
        let preferred = Self.form(Self.ssh(key: nil))
        preferred.use(keys: files)
        #expect(preferred.key == .file("~/.ssh/id_ed25519"))

        let first = Self.form(Self.ssh(key: nil))
        first.use(keys: [files[0]])
        #expect(first.key == .file("~/.ssh/work/deploy"))

        let none = Self.form(Self.ssh(key: nil))
        none.use(keys: [])
        #expect(none.key == .pasted)

        let chosen = Self.form(Self.ssh(key: .pasted))
        chosen.use(keys: files)
        #expect(chosen.key == .pasted && chosen.keys == files)
    }

    @Test("The reason of a failed save stays until what is typed changes")
    func saveProblem() {
        let form = Self.form(Self.ssh())
        form.show(saveProblem: "This user can't be used.")
        #expect(form.problem == .init(message: "This user can't be used.", fix: "Nothing was added."))
        form.type(form.texts)
        #expect(form.problem != nil)
        Self.typing(in: form) { $0.user = "root" }
        #expect(form.problem == nil)

        form.show(saveProblem: "again")
        form.pick(key: .pasted)
        #expect(form.problem == nil)
        form.show(saveProblem: "again")
        form.pick(mode: .mcp)
        #expect(form.problem == nil)
    }

    // MARK: - What a test tries

    @Test("A test tries the host typed: a file's key by its path, a pasted one as the stored key with its text")
    func sshDraft() throws {
        let form = Self.form(Self.ssh())
        Self.typing(in: form) {
            $0.port = "2222"
            $0.passphrase = "open"
        }
        guard case .ssh(let server, let pasted, let passphrase)? = form.draft else {
            Issue.record("no SSH draft")
            return
        }
        #expect(server == SSHServer(host: "example.com", port: 2222, user: "deploy", key: .file("~/.ssh/id_rsa")))
        #expect(pasted == nil && passphrase == "open")
        #expect(ConnectionKeyChoice.file("~/.ssh/id_rsa").serverKey == .file("~/.ssh/id_rsa"))
        #expect(ConnectionKeyChoice.pasted.serverKey == .stored)

        form.pick(key: .pasted)
        #expect(form.draft == nil && !form.isTestReady)
        Self.typing(in: form) { $0.keyText = "KEY" }
        guard case .ssh(let stored, let text, _)? = form.draft else {
            Issue.record("no draft of a pasted key")
            return
        }
        #expect(stored.key == .stored && text == "KEY")
    }

    @Test("Nothing is tested until Host, User, a number in Port and a key are there; the name is not needed")
    func draftRefusals() {
        let form = Self.form(Self.ssh())
        Self.typing(in: form) { $0.serverName = "" }
        #expect(form.isTestReady)
        for empty in [\ConnectionAddForm.Texts.host, \.user, \.port] {
            let was = form.texts
            Self.typing(in: form) { $0[keyPath: empty] = "" }
            #expect(!form.isTestReady)
            form.type(was)
        }
        #expect(!Self.form(Self.ssh(key: nil)).isTestReady)
    }

    @Test("A test of JSON tries its servers with the values typed; JSON that does not read tests nothing")
    func mcpDraft() {
        let form = Self.form(ConnectionAddDraft(text: "{"))
        #expect(!form.isTestReady)
        Self.typing(in: form) {
            $0.config = Self.twoServers
            $0.secretValues = ["K": "key"]
        }
        guard case .mcp(let servers, let values)? = form.draft else {
            Issue.record("no MCP draft")
            return
        }
        #expect(servers.map(\.name) == ["chats", "logs"] && values == ["K": "key"])
    }

    // MARK: - How a test goes

    @Test("A test runs, then shows where it connected and how fast; a failed one shows why")
    func testPassesAndFails() async throws {
        let tests = HeldTests()
        let form = Self.form(Self.ssh(), tests: tests)
        #expect(form.test == nil && form.passedWords.isEmpty)

        form.startTest()
        #expect(form.test?.state == .running)
        #expect(await eventually { tests.servers.count == 1 })
        #expect(tests.servers[0].host == "example.com")
        tests.answer(0, Self.passed)
        await form.testing?.value
        #expect(form.test == Self.passed)
        #expect(form.passedWords == "Connected to deploy@example.com:22 · 0.4 s")

        form.startTest()
        #expect(form.test?.state == .running && form.passedWords.isEmpty)
        #expect(await eventually { tests.tried.count == 2 })
        tests.answer(1, Self.failed)
        await form.testing?.value
        #expect(form.test == Self.failed && !form.canTrust)
    }

    @Test("MCP servers that started say how many tools they have")
    func testOfServers() async {
        let tests = HeldTests()
        let form = Self.form(ConnectionAddDraft(text: #"{"mcpServers": {"logs": {"command": "npx"}}}"#), tests: tests)
        form.startTest()
        #expect(await eventually { tests.tried.count == 1 })
        tests.answer(0, ConnectionsStore.DraftResult(state: .passed(.started(tools: 14))))
        await form.testing?.value
        #expect(form.passedWords == "Started · 14 tools")
    }

    @Test("An edit of what a test tries while it runs drops the test, and its late answer is not shown")
    func editDuringTest() async throws {
        let tests = HeldTests()
        let form = Self.form(Self.ssh(), tests: tests)
        form.startTest()
        let running = try #require(form.testing)
        #expect(await eventually { tests.tried.count == 1 })

        Self.typing(in: form) { $0.host = "other.example" }
        #expect(form.test == nil)
        tests.answer(0, Self.passed)
        await running.value
        #expect(form.test == nil)
    }

    @Test("The name, the environment and the same text again keep what a test found; a key or a kind drops it")
    func whatKeepsATest() async {
        let tests = HeldTests()
        let form = Self.form(Self.ssh(), tests: tests)
        form.startTest()
        #expect(await eventually { tests.tried.count == 1 })
        tests.answer(0, Self.passed)
        await form.testing?.value

        Self.typing(in: form) { $0.serverName = "staging" }
        form.pick(environment: .production)
        form.type(form.texts)
        #expect(form.test == Self.passed)

        form.pick(key: .pasted)
        #expect(form.test == nil)
    }

    @Test("A test started again while one runs shows only the newer one's answer")
    func testAgain() async throws {
        let tests = HeldTests()
        let form = Self.form(Self.ssh(), tests: tests)
        form.startTest()
        let first = try #require(form.testing)
        #expect(await eventually { tests.tried.count == 1 })
        form.startTest()
        let second = try #require(form.testing)
        #expect(await eventually { tests.tried.count == 2 })

        tests.answer(0, Self.failed)
        await first.value
        #expect(form.test?.state == .running)
        tests.answer(1, Self.passed)
        await second.value
        #expect(form.test == Self.passed)
    }

    @Test("A host nobody trusted offers Trust: trusting tests again, a key that can't be kept fails with why")
    func trust() async throws {
        let tests = HeldTests()
        let spy = TrustSpy()
        let form = Self.form(Self.ssh(), tests: tests, trust: spy)
        let key = SSHHostKey(line: "example.com ssh-ed25519 AAAA", fingerprint: "SHA256:abc")
        let asks = ConnectionsStore.DraftResult(
            state: .failed(ConnectionFailure(.notTrusted, detail: "First connection.")),
            hostKey: key
        )
        form.trust()
        #expect(spy.trusted.isEmpty)

        form.startTest()
        #expect(await eventually { tests.tried.count == 1 })
        tests.answer(0, asks)
        await form.testing?.value
        #expect(form.canTrust)

        spy.refusal = "Couldn't save: disk is full"
        form.trust()
        #expect(spy.trusted == ["SHA256:abc example.com"])
        #expect(
            form.test?.state == .failed(ConnectionFailure(.other("Not trusted"), detail: "Couldn't save: disk is full"))
        )
        #expect(!form.canTrust && tests.tried.count == 1)

        form.startTest()
        #expect(await eventually { tests.tried.count == 2 })
        tests.answer(1, asks)
        await form.testing?.value
        spy.refusal = nil
        form.trust()
        #expect(form.test?.state == .running)
        #expect(await eventually { tests.tried.count == 3 })
        tests.answer(2, Self.passed)
        await form.testing?.value
        #expect(form.test == Self.passed)
    }
}
