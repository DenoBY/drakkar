import DrakkarModel
import Foundation
import Testing

@Suite("Codex")
struct CodexAgentTests {
    private let files = CodexLaunchFiles(
        tab: URL(filePath: "/support/codex/tab"),
        sockets: CodexSockets(
            temporary: URL(filePath: "/tmp", directoryHint: .isDirectory),
            support: URL(filePath: "/support", directoryHint: .isDirectory)
        )
    )
    private static let session = "01a2afab-6772-7133-9368-21f24950978b"
    private static let pane = "7B0E3A52-1C9D-4F60-8E11-0A2B3C4D5E6F"
    private static let socket = "/tmp/drakkar-codex/7b0e3a521c9d4f60.sock"

    @Test(
        "A start gives the window its session, the server the permissions, and names the socket Drakkar follows",
        arguments: [
            (AgentStart.new(), AgentLaunchProfile.regular, ["--"]),
            (.request(prompt: "-fix it"), .regular, ["--", "--", "-fix it"]),
            (.resume(sessionID: session), .regular, ["--", "resume", session]),
            (.fork(sessionID: session), .regular, ["--", "fork", session]),
            (
                .resume(sessionID: session), .clean(permissionMode: .manual),
                ["-c", #"sandbox_mode="read-only""#, "-c", #"approval_policy="on-request""#, "--", "resume", session]
            ),
            (
                .new(), .clean(permissionMode: .init(rawValue: "fullAccess")),
                ["-c", #"sandbox_mode="danger-full-access""#, "-c", #"approval_policy="never""#, "--"]
            ),
            (.new(), .clean(permissionMode: .init(rawValue: "ownSettings")), ["--"]),
        ]
    )
    func command(start: AgentStart, profile: AgentLaunchProfile, words: [String]) throws {
        let command = try CodexAgent().command(for: request(start, profile))
        #expect(command.arguments == [Self.socket, "", ""] + words)
        #expect(command.liveSourceAddress == Self.socket)
        #expect(command.environment["DRAKKAR_TOKEN"] == "t0k")
        #expect(!command.arguments.contains { $0.contains("t0k") })
    }

    @Test("A tab gets the folder of its flow and its own for the project's skills, a clean start only its own")
    func flow() throws {
        var tab = request(.new(), .regular, flows: ["/flows/one/"])
        tab.folder = "/shop"
        #expect(try CodexAgent().command(for: tab).arguments[1...2] == ["/flows/one", "/shop"])
        let clean = try CodexAgent().command(
            for: request(.new(), .clean(permissionMode: .manual), flows: ["/flows/one"])
        )
        #expect(clean.arguments[1].isEmpty && clean.arguments[2].isEmpty)
        var scratch = request(.new(), .clean(permissionMode: .manual), flows: ["/flows/one"])
        scratch.folder = "/notes"
        #expect(try CodexAgent().command(for: scratch).arguments[1...2] == ["", "/notes"])
    }

    @Test(
        "A session of an automation starts with what its adapter wrote, and with nothing of a flow or a folder's skills"
    )
    func automationSession() throws {
        let own = CodexContinuation(
            program: "/codex",
            options: ["-c", "a=1"],
            environment: ["TMPDIR": "/run/tmp", "DRAKKAR_TOKEN": "x"]
        )
        let profile = AgentLaunchProfile.automationSession(tools: [.shell], files: AgentOwnValue(own), model: nil)
        let command = try CodexAgent().command(for: request(.resume(sessionID: "id"), profile, flows: ["/flows/one"]))
        #expect(Array(command.arguments.dropFirst()) == ["", "", "-c", "a=1", "--", "resume", "id"])
        #expect(command.line(of: URL(filePath: "/link/codex"))[1] == own.program)
        #expect(command.environment["TMPDIR"] == "/run/tmp" && command.environment["DRAKKAR_TOKEN"] != "x")
        let missing = AgentLaunchProfile.automationSession(tools: [], files: AgentOwnValue("other"), model: nil)
        #expect(throws: AgentLaunchError.self) { try CodexAgent().command(for: request(.new(), missing)) }
    }

    @Test("Codex is offered everywhere, on servers too, and its workspaces do not move yet")
    func offered() {
        #expect(AgentKind.offered.contains(.codex))
        let able: Set<AgentAbility> = [.ask, .scratch, .inbox, .automations, .flows, .servers]
        #expect(AgentKind.offered(for: .modelOfChat, onServer: true) == [.codex])
        for ability in AgentAbility.allCases where ability != .modelOfChat {
            #expect(AgentKind.offered(for: ability) == (able.contains(ability) ? [.claude, .codex] : [.claude]))
            #expect(AgentKind.offered(for: ability, onServer: true) == AgentKind.offered(for: ability))
        }
        #expect(AgentDefinitions.known.flowAgents == [.claude, .codex])
        #expect(AgentDefinitions.known.packedAgents.contains(.codex))
    }

    @Test("The version is the number codex prints")
    func version() {
        #expect(CodexAgent.version(in: "codex-cli 0.180.0\n") == "0.180.0")
        #expect(CodexAgent.version(in: "command not found") == nil)
    }

    @Test("The lists of the user's config go on in Drakkar's")
    func userConfig() {
        let config = CodexUserConfig(
            toml: """
                model = "gpt-6-luna"
                project_doc_fallback_filenames = [ # the ] of a comment
                  "NOTES \\"b\\".md",
                  'TEAM.md',
                ]

                [profiles.other]
                project_doc_fallback_filenames = ["OTHER.md"]
                """
        )
        #expect(config.projectDocuments == [#"NOTES "b".md"#, "TEAM.md"])
        #expect(
            CodexUserConfig(toml: "[profiles.other]\nproject_doc_fallback_filenames = ['X']").projectDocuments.isEmpty
        )
    }

    @Test(arguments: [("gpt-6-luna", true), ("-c", false), ("", false)])
    func aChosenModelIsTheServersAndNeverAnOption(_ model: String, isTaken: Bool) throws {
        var request = request(.request(prompt: "Hi"), .clean(permissionMode: .manual))
        let plain = try CodexAgent().command(for: request).arguments
        request.model = model
        let words = try CodexAgent().command(for: request).arguments
        let end = try #require(words.firstIndex(of: "--"))
        #expect(words[..<end].contains(#"model="\#(model)""#) == isTaken)
        #expect((words == plain) == !isTaken)
    }

    private func request(
        _ start: AgentStart,
        _ profile: AgentLaunchProfile,
        flows: [String] = []
    ) -> AgentCommandRequest {
        AgentCommandRequest(
            session: start,
            addedFolders: [],
            profile: profile,
            flowFolders: flows,
            files: AgentOwnValue(files),
            agentID: Self.pane,
            hookURL: "http://127.0.0.1:9/hook",
            token: "t0k"
        )
    }
}
