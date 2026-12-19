import DrakkarMachineLink
import DrakkarRemote
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

/// Connect a server over a fake ssh: the card's questions, the key, the first look.
@MainActor
@Suite(.hangGuard)
struct ServerConnectorTests {
    static let hostKeyQuestion = AskpassPrompt(
        kind: .hostKey,
        text: """
            The authenticity of host 'dev-4 (10.0.4.12)' can't be established.
            ED25519 key fingerprint is SHA256:k3Yx9.
            Are you sure you want to continue connecting (yes/no/[fingerprint])?
            """
    )
    static let passwordQuestion = AskpassPrompt(kind: .password, text: "deploy@dev-4's password: ")

    final class Made {
        var sessions: [FakeSession] = []
        var targets: [(ConnectTarget, String?)] = []
    }

    let made = Made()

    func connector(
        check: ServerCheck = .ready,
        signIns: [FakeSession.SignIn] = [],
        route: SSHRoute = .direct,
        publicKey: @escaping () throws -> String = { "ssh-ed25519 AAAAmac me@mac\n" },
        onKeyFile: @escaping (ConnectTarget, String) -> Void = { _, _ in },
        connected: @escaping (ConnectTarget) -> Void = { _ in }
    ) -> (ServerConnector, ConnectServerModel) {
        let made = made
        let connector = ServerConnector(
            makeSession: { target, keyFile, prompts in
                made.targets.append((target, keyFile))
                // The planned sign-ins are the first session's: a session made again signs in at once.
                let session = FakeSession(
                    prompts: prompts,
                    check: check,
                    signIns: made.sessions.isEmpty ? signIns : [],
                    route: route
                )
                made.sessions.append(session)
                return session
            },
            makeChecker: { session in FakeChecker(session: session) },
            publicKey: publicKey,
            pickKeyFile: { "/Users/me/.ssh/dev4" },
            onKeyFile: onKeyFile
        )
        let model = ConnectServerModel(
            hosts: [SSHHostChoice(name: "dev-4", address: "deploy@dev-4")],
            connector: connector,
            connected: connected,
            closed: {}
        )
        connector.model = model
        return (connector, model)
    }

    @Test func questionsGoThroughTheCardAndTheServerIsLookedAt() async throws {
        var connected: ConnectTarget?
        let (connector, model) = connector(
            signIns: [.init(asks: [Self.hostKeyQuestion, Self.passwordQuestion])],
            connected: { connected = $0 }
        )
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .hostKey(type: "ED25519", fingerprint: "SHA256:k3Yx9") })
        model.confirm()
        #expect(await eventually { model.stage == .question("deploy@dev-4's password: ") })
        model.secret = "pw"
        model.confirm()
        #expect(await eventually { connected != nil })
        #expect(model.stage == .connecting(.setUp))
        #expect(made.targets.first?.0.configHost == "dev-4")
        let session = try #require(made.sessions.first)
        #expect(await session.answers == [.text("yes"), .text("pw")])
        #expect(connector.connected?.check.os == "Linux")
    }

    @Test func aRefusedKeyIsAddedWithThePasswordOnce() async throws {
        let (connector, model) = connector(
            signIns: [
                .init(failure: .authenticationFailed),
                .init(asks: [Self.passwordQuestion]),
            ]
        )
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .noKey(.offered(showsCommands: false)) })
        model.confirm()
        #expect(model.stage == .noKey(.password))
        model.secret = "secret"
        model.confirm()
        #expect(await eventually { model.stage == .noKey(.added) })
        let session = try #require(made.sessions.first)
        #expect(await session.answers == [.text("secret")])
        let run = try #require(await session.runs.last)
        #expect(run.command == ServerConnector.appendKey)
        #expect(run.input == Array("ssh-ed25519 AAAAmac me@mac\n".utf8))
        model.confirm()
        #expect(await eventually { connector.connected != nil })
        // One session for the server: the one signed in with the password goes on.
        #expect(made.sessions.count == 1)
    }

    @Test func throughAJumpHostThePasswordForTheKeyGoesToNoQuestionAndEachShowsInTheCard() async throws {
        let jumpQuestion = AskpassPrompt(kind: .password, text: "me@bastion's password: ")
        let (connector, model) = connector(
            signIns: [
                .init(failure: .authenticationFailed),
                .init(asks: [jumpQuestion, Self.passwordQuestion]),
            ],
            route: .jump("bastion")
        )
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .noKey(.offered(showsCommands: false)) })
        model.confirm()
        model.secret = "secret"
        model.confirm()
        for (question, answer) in [(jumpQuestion, "jump"), (Self.passwordQuestion, "secret")] {
            #expect(await eventually { model.stage == .question(question.text) })
            model.secret = answer
            model.confirm()
        }
        #expect(await eventually { model.stage == .noKey(.added) })
        let session = try #require(made.sessions.first)
        #expect(await session.answers == [.text("jump"), .text("secret")])
        withExtendedLifetime(connector) {}
    }

    @Test func aWrongPasswordForTheKeySaysWhyAndAsksAgain() async throws {
        let (connector, model) = connector(
            signIns: [
                .init(failure: .authenticationFailed),
                .init(asks: [Self.passwordQuestion, Self.passwordQuestion]),
            ]
        )
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .noKey(.offered(showsCommands: false)) })
        model.confirm()
        model.secret = "wrong"
        model.confirm()
        #expect(await eventually { model.keyFailure != nil })
        #expect(model.stage == .noKey(.password))
        #expect(model.keyFailure == "Permission denied: deploy@dev-4 did not take the password.")
        let session = try #require(made.sessions.first)
        #expect(await session.answers == [.text("wrong"), .cancel])
        #expect(await session.runs.isEmpty)
        withExtendedLifetime(connector) {}
    }

    @Test func noPublicKeyShowsHowToMakeOneAndRetries() async throws {
        final class Key: @unchecked Sendable {
            // Read and written on the main actor only.
            var line: String?
        }
        let key = Key()
        let (connector, model) = connector(signIns: [.init(failure: .authenticationFailed)]) {
            guard let line = key.line else { throw CocoaError(.fileReadNoSuchFile) }
            return line
        }
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .noKey(.missing) })
        model.confirm()
        #expect(model.stage == .noKey(.missing))
        key.line = "ssh-ed25519 AAAAnew me@mac"
        model.confirm()
        #expect(model.stage == .noKey(.offered(showsCommands: false)))
        withExtendedLifetime(connector) {}
    }

    @Test func anotherKeyFileIsKeptForTheMachineAndUsed() async throws {
        var kept: String?
        let (connector, model) = connector(
            signIns: [.init(failure: .authenticationFailed)],
            onKeyFile: { _, file in kept = file }
        )
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .noKey(.offered(showsCommands: false)) })
        model.useAnotherKey()
        #expect(await eventually { connector.connected != nil })
        #expect(kept == "/Users/me/.ssh/dev4")
        #expect(made.targets.map(\.1) == [nil, "/Users/me/.ssh/dev4"])
        #expect(await made.sessions[0].closed == 1)
    }

    @Test func failuresSayWhyAndOtherSystemsAreNotLinux() async throws {
        let refused = SSHFailure.unreachable("ssh: connect to host dev-4: No route to host")
        // The card holds its connector weakly: the test holds it, as the window does.
        let (first, model) = connector(signIns: [.init(failure: refused)])
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .unreachable("ssh: connect to host dev-4: No route to host") })

        var mac = ServerCheck.ready
        mac.os = "Darwin"
        mac.architecture = "arm64"
        let (second, other) = connector(check: mac)
        other.pick(other.hosts[0])
        #expect(await eventually { other.stage == .notLinux("macOS (Darwin arm64)") })
        withExtendedLifetime((first, second)) {}
    }

    @Test func cancelDismissesTheQuestionAndClosesTheSession() async throws {
        let (connector, model) = connector(signIns: [.init(asks: [Self.passwordQuestion])])
        model.pick(model.hosts[0])
        #expect(await eventually { model.stage == .question("deploy@dev-4's password: ") })
        model.cancel()
        let session = try #require(made.sessions.first)
        #expect(await eventually { await session.answers == [.cancel] })
        #expect(await eventually { await session.closed == 1 })
        #expect(connector.connected == nil)
    }

    @Test func aTypedAddressKeepsItsUserAndPort() throws {
        let typed = try SSHTarget(ConnectTarget(name: "box", address: "root@box.example.org", port: 2222), keyFile: nil)
        #expect(typed.host == "box.example.org" && typed.user == "root" && typed.port == 2222)
        // The config's port, as the config has it when ssh runs.
        let configured = try SSHTarget(
            ConnectTarget(name: "dev-4", address: "deploy@dev-4", port: 2200, configHost: "dev-4"),
            keyFile: "/k"
        )
        #expect(configured.host == "dev-4" && configured.user == nil && configured.port == nil)
        #expect(configured.identityFile == "/k")
        #expect(ServerConnector.hostKey(in: Self.hostKeyQuestion.text) == ("ED25519", "SHA256:k3Yx9"))
        // OpenSSH 9.8 and later.
        let newer =
            "The authenticity of host '[127.0.0.1]:41009' can't be established.\n"
            + "ED25519 key fingerprint is: SHA256:UZrk/yPU\nThis key is not known by any other names."
        #expect(ServerConnector.hostKey(in: newer) == ("ED25519", "SHA256:UZrk/yPU"))
    }
}

/// The first look at a server through its fake ssh.
struct FakeChecker: ServerChecking {
    let session: any DrakkarMachineLink.ServerSession

    func check() async throws(HostInstallFailure) -> ServerCheck {
        let run: RemoteRun
        do {
            run = try await session.run(RemoteCommand(["drakkar-check 1"]), input: [], limit: nil)
        } catch {
            throw .ssh(error)
        }
        guard let fake = session as? FakeSession else { throw .failed(run.output) }
        return await fake.check
    }
}
