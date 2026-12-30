#if DEBUG
    import DrakkarModel
    import Foundation

    /// Unlike Claude Code wherever an agent may differ: it picks its session's id itself, names several files in one
    /// hook, lists no processes, packs a flow its own way and makes no copies.
    package struct FakeAgent: AgentDefinition {
        package init() {}

        package var kind: AgentKind { .fake }
        package var displayName: String { "Fake" }
        package var productName: String { "Fake Agent" }
        package var maker: String { "Drakkar" }
        package var mark: String { "◆" }
        package var installGuide: URL? { nil }
        package var signInCommand: String { "fake sign-in" }
        package var asksToSignIn: Bool { true }
        package var tellsCost: Bool { true }
        package var tellsContext: Bool { true }
        package var takesTypedText: Bool { true }
        package var sendsQueueOnceInterrupted: Bool { false }
        package var minimumVersion: AgentVersion? { nil }
        package var updateCommand: String { "fake update" }
        package var abilities: Set<AgentAbility> { Set(AgentAbility.allCases) }
        package var serverSetup: AgentServerSetup? {
            AgentServerSetup(
                signInWays: [
                    AgentSignInWay(.account, title: "Fake account", note: "", paste: nil),
                    AgentSignInWay(
                        .apiKey,
                        title: "Fake key",
                        note: "",
                        paste: .init(label: "Key", prompt: "fake-…", isSecret: true)
                    ),
                ],
                statusCommand: "fake status",
                source: "fake.example",
                tools: ["curl"],
                muslTools: ["curl"]
            )
        }
        package var instructionFiles: String { "FAKE.md" }
        package var instructionFolders: [String] { ["~/.fake"] }
        package var flowDialect: (any FlowDialect)? { FakeFlowDialect() }
        package var sessionVariables: SessionVariables {
            SessionVariables(names: ["FAKE_SESSION"], prefix: "FAKE_SESSION_")
        }
        package var timings: AgentTimings {
            AgentTimings(wakeGrace: .seconds(10), promptGrace: .seconds(60))
        }
        package var profile: AgentProfile {
            AgentProfile(
                kind: .fake,
                files: AgentFileSet(agent: "fake", reader: productName, roots: ["FAKE.md"], neverCarried: []),
                worktrees: AgentWorktreeConvention(id: "fake", displayName: displayName, pathRules: [])
            )
        }

        package func usage(statusLine body: Data) throws -> AgentUsage {
            let line = try JSONDecoder().decode(FakeStatusLine.self, from: body)
            return AgentUsage(
                sessionID: line.chat,
                model: line.engine,
                fiveHour: line.spent.map {
                    AgentUsage.Limit(percent: $0, resetsAt: line.resets.map(Date.init(timeIntervalSince1970:)))
                }
            )
        }

        package var permissionModes: [AgentPermissionMode] {
            [
                AgentPermissionMode(id: .manual, label: "Manual", explanation: "Asks first."),
                AgentPermissionMode(id: Self.free, label: "Free", explanation: "Never asks.", isUnsafe: true),
            ]
        }
        package static let free = AgentPermissionMode.Name(rawValue: "free")
        package var models: [AgentModel] { [AgentModel(id: "fake-1", label: "Fake 1")] }
        package var newAutomationModel: String? { nil }
        package var proxyProbe: AgentProxyProbe { AgentProxyProbe(host: "fake.example") }

        package func newSessionID() -> String? { nil }

        package func ownsVariable(_ name: String) -> Bool { name.hasPrefix("FAKE_") }

        package func command(for request: AgentCommandRequest) throws(AgentLaunchError) -> AgentCommand {
            guard let files = request.files.read(as: FakeLaunchFiles.self) else { throw .filesMissing }
            let session: [String] =
                switch request.session {
                case .new, .request: []
                case .resume(let id): ["--continue", id]
                case .fork(let id, _): ["--copy", id]
                }
            return AgentCommand(
                arguments: ["--hooks", files.hooks] + session + (request.session.prompt.map { ["--", $0] } ?? []),
                environment: [
                    DrakkarEnvironment.agentID: request.agentID,
                    DrakkarEnvironment.token: request.token,
                    DrakkarEnvironment.hookURL: request.hookURL,
                ],
                liveSourceAddress: files.socket
            )
        }
    }

    package struct FakeLaunchFiles: Sendable, Hashable {
        package var hooks: String
        package var socket: String?

        package init(hooks: String, socket: String? = nil) {
            self.hooks = hooks
            self.socket = socket
        }
    }

    struct FakeStatusLine: Codable {
        var chat: String?
        var engine: String?
        var spent: Int?
        var resets: Double?
    }

    struct FakeHook: Codable {
        enum Moment: String, Codable {
            case opened, asked, blocked, finished, spent, closed, changing
        }

        var moment: Moment
        var chat: String
        var folder: String?
        var text: String?
        var files: [String]?
    }

    /// Takes less rules than any real agent, and nothing of a flow runs by itself in it.
    package struct FakeFlowDialect: FlowDialect {
        package init() {}

        package var rulesLimit: Int? { 300 }
        package var reservedNames: [String] { [] }
        package func hookFolder(_ name: String) -> String { "fake/\(name)" }
        package func files(of flow: Flow, log: DrakkarLog?) -> [String: FlowPluginFile] { [:] }
        package func loadCommands(in text: String) -> [String] { [] }
        package func runs(of line: FlowLine) -> [String] { [] }
    }
#endif
