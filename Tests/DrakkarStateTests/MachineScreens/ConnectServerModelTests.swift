import DrakkarState
import Testing

@MainActor
private final class RecordingConnector: ServerConnecting {
    var calls: [String] = []

    func connect(to target: ConnectTarget) { calls.append("connect \(target.address):\(target.port)") }
    func trustHostKey() { calls.append("trust") }
    func answer(_ secret: String) { calls.append("answer \(secret)") }
    func addKey(password: String) { calls.append("addKey \(password)") }
    func useAnotherKey() { calls.append("anotherKey") }
    func checkPublicKey() { calls.append("checkKey") }
    func cancel() { calls.append("cancel") }
}

@MainActor
struct ConnectServerModelTests {
    fileprivate let connector = RecordingConnector()

    func model(
        hosts: [SSHHostChoice]? = nil,
        connected: @escaping (ConnectTarget) -> Void = { _ in },
        closed: @escaping () -> Void = {}
    ) -> ConnectServerModel {
        ConnectServerModel(
            hosts: hosts ?? [
                SSHHostChoice(name: "dev-1", address: "deploy@10.0.4.12", isAdded: true),
                SSHHostChoice(name: "dev-4", address: "deploy@dev-4.example.net"),
                SSHHostChoice(name: "dev-5", address: "deno@10.0.4.15", jump: "jump"),
            ],
            connector: connector,
            connected: connected,
            closed: closed
        )
    }

    @Test func theFirstHostNotAddedIsHighlightedAndArrowsSkipAddedOnes() {
        let model = model()
        #expect(model.highlighted == "dev-4")
        model.move(by: 1)
        #expect(model.highlighted == "dev-5")
        model.move(by: 1)
        #expect(model.highlighted == "dev-5")
        model.move(by: -1)
        model.move(by: -1)
        #expect(model.highlighted == "dev-4")
    }

    @Test func theQueryMatchesNamesAndAddressesAndTellsAnAddedMatch() {
        let model = model()
        model.query = "10.0.4"
        model.queryChanged()
        #expect(model.matches.map(\.name) == ["dev-1", "dev-5"])
        #expect(model.addedMatch?.name == "dev-1")
        #expect(model.highlighted == "dev-5")
    }

    @Test func aTypedAddressConnectsWhenNoHostMatches() {
        let model = model(hosts: [])
        #expect(!model.canConfirm)
        model.query = "root@box.example.org"
        model.queryChanged()
        #expect(model.pickedTarget == ConnectTarget(name: "box", address: "root@box.example.org"))
        model.port = "70000"
        #expect(!model.canConfirm)
        model.port = "2222"
        model.confirm()
        #expect(connector.calls == ["connect root@box.example.org:2222"])
        #expect(model.stage == .connecting(.ssh))
    }

    @Test func theNameIsTheConfigsHostUntilTheUserTypesAnother() {
        let model = model()
        #expect(model.nameField == "dev-4")
        model.nameField = "hetzner box"
        model.confirm()
        #expect(model.target?.name == "hetzner box")
        #expect(model.subtitle == "hetzner box · deploy@dev-4.example.net")
    }

    @Test func anEmptyNameIsTheSuggestedOne() {
        let model = model(hosts: [])
        model.query = "root@203.0.113.148"
        model.nameField = "  "
        #expect(model.name == "203.0.113.148")
        #expect(model.nameProblem == nil)
        model.confirm()
        #expect(model.target?.name == "203.0.113.148")
    }

    @Test func aNameTakenIsSuggestedWithANumberAndRefusedWhenTyped() {
        let model = ConnectServerModel(
            hosts: [],
            connector: connector,
            machineNames: ["box", "Hetzner", "This Mac"],
            connected: { _ in },
            closed: {}
        )
        model.query = "root@box.example.org"
        #expect(model.suggestedName == "box-2")
        #expect(model.nameProblem == nil)
        model.nameField = "hetzner"
        #expect(model.nameProblem == "Another machine is named Hetzner.")
        #expect(!model.canConfirm)
        model.confirm()
        #expect(connector.calls.isEmpty)
        model.nameField = "this mac"
        #expect(model.nameProblem == "Another machine is named This Mac.")
        model.nameField = "box/1"
        #expect(model.nameProblem == "Use letters, digits, spaces, . - and _ in the name.")
        model.nameField = "hetzner-2"
        #expect(model.canConfirm)
    }

    @Test func noProblemShowsBeforeAServerIsPicked() {
        let model = model(hosts: [])
        model.nameField = "box/1"
        #expect(model.nameProblem == nil)
    }

    @Test func aTypedIPAddressIsNamedWhole() {
        let model = model(hosts: [])
        model.query = "root@203.0.113.148"
        model.queryChanged()
        #expect(model.pickedTarget?.name == "203.0.113.148")
    }

    @Test func aHostOfTheConfigConnectsOnTheConfigsPort() {
        let model = model(hosts: [SSHHostChoice(name: "dev-4", address: "deploy@dev-4.example.net", port: 2200)])
        model.port = "2222"
        #expect(model.pickedTarget?.port == 2200)
        model.port = "x"
        #expect(model.canConfirm)
        model.confirm()
        #expect(connector.calls == ["connect deploy@dev-4.example.net:2200"])
    }

    @Test func eachStageNamesItsActionAndKeys() {
        let model = model()
        #expect(model.actionTitle == "Connect")
        #expect(KeyHint.line(model.hints) == "↑↓ pick · ↵ connect · Esc cancel")
        model.confirm()
        #expect(!model.canConfirm)
        #expect(KeyHint.line(model.hints) == "Esc cancel")
        model.asksHostKey(type: "ED25519", fingerprint: "SHA256:x")
        #expect(model.actionTitle == "Trust and connect")
        model.unreachable("timed out")
        #expect(model.actionTitle == "Try again")
        model.notLinux("macOS (Darwin arm64)")
        #expect(!model.canConfirm)
        #expect(KeyHint.line(model.hints) == "Esc close")
    }

    @Test func anAnswerGoesToSshOnceAndIsNotKept() {
        let model = model()
        model.confirm()
        model.asks("Verification code:")
        #expect(!model.canConfirm)
        model.secret = "123456"
        model.confirm()
        #expect(model.secret.isEmpty)
        #expect(connector.calls.last == "answer 123456")
        #expect(model.stage == .connecting(.ssh))
    }

    @Test func aMissingKeyIsAddedWithThePasswordAndThenConnects() {
        let model = model()
        model.confirm()
        model.lacksKey()
        #expect(model.actionTitle == "Add this Mac's key…")
        model.toggleCommands()
        #expect(model.stage == .noKey(.offered(showsCommands: true)))
        #expect(model.copyIDCommand == "ssh-copy-id -i ~/.ssh/id_ed25519.pub deploy@dev-4.example.net")
        #expect(model.configBlock.contains("IdentityFile ~/.ssh/dev-4_ed25519"))
        model.confirm()
        #expect(model.stage == .noKey(.password))
        #expect(!model.canConfirm)
        model.secret = "pw"
        model.confirm()
        #expect(connector.calls.last == "addKey pw")
        model.keyAdded()
        #expect(model.actionTitle == "Connect")
        model.confirm()
        #expect(connector.calls.last == "connect deploy@dev-4.example.net:22")
    }

    @Test func aWrongPasswordAsksAgainWithTheReason() {
        let model = model()
        model.confirm()
        model.lacksKey()
        model.confirm()
        model.secret = "bad"
        model.confirm()
        model.keyNotAdded("Permission denied: deploy@dev-4.example.net did not take the password.")
        #expect(model.stage == .noKey(.password))
        #expect(model.keyFailure == "Permission denied: deploy@dev-4.example.net did not take the password.")
        #expect(model.secret.isEmpty)
        model.secret = "good"
        model.confirm()
        #expect(model.keyFailure == nil)
        #expect(connector.calls.last == "addKey good")
    }

    @Test func aMissingKeyShowsTheCommandAndRetries() {
        let model = model()
        model.confirm()
        model.lacksPublicKey()
        #expect(model.actionTitle == "Retry")
        #expect(model.canConfirm)
        #expect(model.keygenCommand == "ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519")
        model.confirm()
        #expect(connector.calls.last == "checkKey")
    }

    @Test func cancelStopsAConnectionUnderWayAndCloses() {
        var closed = 0
        let model = model(closed: { closed += 1 })
        model.cancel()
        #expect(connector.calls.isEmpty)
        model.confirm()
        model.cancel()
        #expect(connector.calls.last == "cancel")
        #expect(closed == 2)
    }

    @Test func connectedHandsTheServerToTheSetup() {
        var handed: ConnectTarget?
        let model = model(connected: { handed = $0 })
        model.confirm()
        model.reached(.check)
        model.connected()
        #expect(handed?.name == "dev-4")
        #expect(model.stage == .connecting(.setUp))
    }
}
