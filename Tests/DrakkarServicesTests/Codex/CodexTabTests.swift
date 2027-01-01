import Darwin
import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The tab script with `Scripts/fake-codex.sh` in place of Codex: its processes, sockets and settings are real.
@Suite("A Codex tab", .serialized)
struct CodexTabTests {
    @Test("The tab's own source names the session, its question, the answer and the interrupted turn")
    func tells() async throws {
        let tab = try await CodexTabStand()
        let run = try await tab.start()
        let session = try #require(await run.session)

        run.type("run git push")
        #expect(await run.prints("Context: Rule"))
        #expect(await run.prints("Allow git push? (y)"))
        #expect(await eventually { run.news.contains { $0.asks == "git push" } })
        run.type("y")
        #expect(await run.prints("Ran git push."))
        #expect(await eventually { run.news.contains { $0.presence?.status == .busy } })
        #expect(await eventually { tab.hooks.all.contains { $0.contains(#""Stop""#) } })

        run.type("work")
        #expect(await run.prints("Working."))
        let ended = run.news.count
        run.type("\u{1B}")
        #expect(await run.prints("Interrupted."))
        #expect(await eventually { run.news.dropFirst(ended).contains { $0.presence?.status == .idle } })
        #expect(run.news.allSatisfy { $0.presence.map { $0.sessionID == session && $0.pid > 0 } ?? true })

        run.type("child ls")
        #expect(await run.prints("Allow ls? (y)"))
        run.type("y")
        #expect(await run.prints("Child ran ls."))
        #expect(!run.output.contains("Answered by a client"))

        run.type("/exit")
        #expect(await run.ends() == 0)
        #expect(await run.leavesNothing())
    }

    @Test("Codex trusts Drakkar's hooks by the hashes it tells, and refuses what they refuse")
    func trust() async throws {
        let tab = try await CodexTabStand(refusingEdits: "That file is another workspace's.")
        let first = try await tab.start()
        _ = try #require(await first.session)
        first.type("patch /elsewhere/a.txt /elsewhere/b.txt")
        #expect(await first.prints("Edit refused: That file is another workspace's."))
        #expect(!first.news.contains { $0.event?.status == .error })
        first.type("/exit")
        _ = await first.ends()
    }

    @Test("Neither a killed window nor a killed tab leaves a process or a socket", arguments: ["window", "tab"])
    func killed(what: String) async throws {
        let tab = try await CodexTabStand()
        let run = try await tab.start()
        _ = try #require(await run.session)
        let window = try #require(await run.windowProcess)
        kill(what == "tab" ? run.processID : window, SIGKILL)
        _ = await run.ends()
        #expect(await run.leavesNothing())
    }

    @Test("A tab asked for a new window keeps its server and its end", arguments: ["exit", "crash", "kill"])
    func reopened(end: String) async throws {
        let tab = try await CodexTabStand()
        let run = try await tab.start(inTerminal: true)
        let session = try #require(await run.session)
        run.press("Hello\r")
        #expect(await run.prints("Fake codex: Hello"))
        let request = URL(filePath: tab.sockets.path(of: .reopen, ofPane: tab.pane))
        try AtomicFile.write(Data(session.utf8), to: request)
        #expect(await run.opens(2))
        #expect(await eventually { !FileManager.default.fileExists(atPath: request.path) })
        switch end {
        case "kill": kill(try #require(await run.windowProcess), SIGKILL)
        default: run.press((end == "exit" ? "/exit" : end) + "\n")
        }
        let status = await run.ends()
        #expect(status == (end == "exit" ? 0 : end == "crash" ? 1 : 137), "\(run.output)")
        #expect(await run.leavesNothing())
    }

    @Test("A server that died ends the tab with its reason, and a new start resumes the session")
    func crashed() async throws {
        let tab = try await CodexTabStand()
        let run = try await tab.start()
        let session = try #require(await run.session)
        run.type("crash")
        #expect(await run.ends() == 1)
        #expect(run.output.contains("The Codex server of this tab stopped."))
        #expect(!run.output.contains("Terminated"))
        #expect(await run.leavesNothing())

        let again = try await tab.start(.resume(sessionID: session))
        #expect(await again.session == session)
        again.type("hello")
        #expect(await again.prints("Fake codex: hello"))
        again.type("/exit")
        _ = await again.ends()
    }

    @Test("A server asked about the hooks that is slow to stop leaves no word of bash in the tab")
    func slowToStop() async throws {
        let tab = try await CodexTabStand()
        let run = try await tab.start(program: try tab.fakeWithShortServerSlowToDieOfSIGTERM())
        _ = try #require(await run.session)
        run.type("/exit")
        #expect(await run.ends() == 0)
        #expect(!run.output.contains("Terminated"), "\(run.output)")
    }

    @Test("A text of Drakkar starts a turn of the session, and is not taken once the tab is gone")
    func courier() async throws {
        let tab = try await CodexTabStand()
        let run = try await tab.start()
        let session = try #require(await run.session)
        run.type("work")
        #expect(await run.prints("Working."))
        let courier = try #require(tab.courier(to: session))
        #expect(await courier("--report: ws-1 is done"))
        run.type("done")
        #expect(await run.prints("Fake codex: --report: ws-1 is done"))
        #expect(tab.prompts.all == [.user, .wake])
        let notes = try #require(tab.courier(to: session, isFromUser: true))
        #expect(await notes("Two notes"))
        #expect(await run.prints("Fake codex: Two notes"))
        #expect(tab.prompts.all == [.user, .wake, .user])
        run.type("/exit")
        _ = await run.ends()
        #expect(await courier("late") == false)
    }

    @Test("The server gets the skills and the proxy, keeps the user's sandbox, and its settings hold no secret")
    func settings() async throws {
        let tab = try await CodexTabStand(proxy: ["HTTPS_PROXY": "http://me:pw@proxy.example:8080"])
        let skills = try tab.folder.folder("flow/skills")
        let run = try await tab.start(flows: [skills.deletingLastPathComponent()])
        _ = try #require(await run.session)

        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(!words.contains("t0k") && !words.contains("pw@"))
        #expect(!words.contains("sandbox_mode"))
        #expect(words.contains("features.default_mode_request_user_input=true"))
        #expect(words.contains("suppress_unstable_features_warning=true"))
        #expect(words.contains("project_doc_max_bytes=262144"))
        for event in ["SessionStart", "UserPromptSubmit", "SubagentStart"] {
            let hook = words.split(separator: "\n").first { $0.hasPrefix("hooks.\(event)=") }
            #expect(hook?.contains("additionalContextLimit=0") == true)
        }
        run.type("env DRAKKAR_PLANS")
        #expect(await run.prints("DRAKKAR_PLANS="))
        let plans = try #require(run.output.split(separator: "DRAKKAR_PLANS=").last?.split(separator: "\n").first)
        #expect(words.contains(#"sandbox_workspace_write.writable_roots=["\#(plans)"]"#))
        #expect(plans.contains("/codex/plans/") && FileManager.default.fileExists(atPath: String(plans)))

        run.type("env HTTPS_PROXY")
        #expect(await run.prints("HTTPS_PROXY=http://me:pw@proxy.example:8080"))
        run.type("skills")
        #expect(await run.prints(skills.path(percentEncoded: false).trimmingCharacters(in: ["/"])))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("The user's own limit of a project's instructions stays")
    func usersDocumentLimit() async throws {
        let tab = try await CodexTabStand()
        let home = try tab.folder.folder("home")
        try tab.folder.write("project_doc_max_bytes = 40000\n", to: "home/config.toml")
        let run = try await tab.start(environment: ["CODEX_HOME": home.path(percentEncoded: false)])
        _ = try #require(await run.session)
        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(!words.contains("project_doc_max_bytes"))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("The tab tells the context of each turn, less after a compaction, and none in a new conversation")
    func context() async throws {
        let tab = try await CodexTabStand()
        let home = try tab.folder.folder("home")
        let run = try await tab.start(environment: ["CODEX_HOME": home.path(percentEncoded: false)])
        _ = try #require(await run.session)
        let told = { run.news.compactMap { if case .notice(.usage(_, _, let usage)) = $0 { usage } else { nil } }.last }
        run.type("one")
        #expect(await eventually { told()?.context?.usedTokens == 30_000 })
        run.type("two")
        #expect(await eventually { told()?.context?.usedTokens == 60_000 && told()?.context?.percent == 19 })
        run.type("compact")
        #expect(await eventually { told()?.context?.usedTokens == 20_000 })
        run.type("/new")
        #expect(await eventually { told().map { $0.sessionID != nil && $0.context == nil } ?? false })
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("Codex goes on warning of an unfinished feature the user turned on")
    func usersUnfinishedFeature() async throws {
        let tab = try await CodexTabStand()
        let run = try await tab.start(environment: ["FAKE_CODEX_UNFINISHED": "code_mode"])
        _ = try #require(await run.session)
        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(words.contains("features.default_mode_request_user_input=true"))
        #expect(!words.contains("suppress_unstable_features_warning"))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("A session that began as a question goes on with what it needs, and no other start asks for it")
    func question() async throws {
        let continuation = CodexContinuation(program: "/real/codex", options: ["-c", "a=1"], environment: [:])
        let launcher = CodexLauncher(
            endpoint: HookEndpoint(url: try #require(URL(string: "http://127.0.0.1:1/hook")), token: "t0k"),
            files: CodexLaunchFiles(
                tab: URL(filePath: "/tab"),
                sockets: CodexSockets(temporary: URL(filePath: "/t"), support: URL(filePath: "/s"))
            ),
            question: { session, copy, folders, _ in
                #expect(copy.path == "/copy" && folders.map(\.path) == ["/left-out", "/flow"])
                return session == "asked" ? continuation : nil
            }
        )
        func arguments(_ start: AgentStart, _ profile: AgentLaunchProfile = .regular) async throws -> [String] {
            let place = AgentLaunchPlace(
                directory: URL(filePath: "/copy"),
                additionalDirectories: [URL(filePath: "/left-out")],
                flowFolders: [URL(filePath: "/flow")],
                profile: profile
            )
            return try await launcher.launch(start, program: URL(filePath: "/link"), agentID: "p", in: place).arguments
        }
        for start in [AgentStart.resume(sessionID: "asked"), .fork(sessionID: "asked")] {
            let words = try await arguments(start)
            #expect(words.first == "/real/codex" && words.contains("a=1"))
        }
        for start in [AgentStart.resume(sessionID: "other"), .new()] {
            let words = try await arguments(start)
            #expect(words.first == "/link" && !words.contains("a=1"))
        }
        let clean = try await arguments(.resume(sessionID: "asked"), .clean(permissionMode: .manual))
        #expect(!clean.contains("a=1"))
    }

    @Test("The hooks and subagents of the flow run beside Drakkar's, from the flow's own folder")
    func flow() async throws {
        let tab = try await CodexTabStand()
        let gate = Self.hook(
            "gate",
            ["PreToolUse": Self.command(#""$DRAKKAR_FLOW/hooks/gate/check.sh""#)],
            script: "#!/bin/sh\necho \"Not now, from ${DRAKKAR_FLOW##*/}.\" >&2\nexit 2\n"
        )
        let folder = try tab.build([gate, Self.subagent("reviewer", "developer_instructions = \"Review.\"")])
        let run = try await tab.start(flows: [folder])
        _ = try #require(await run.session)
        run.type("patch a.txt")
        #expect(await run.prints("Edit refused: Not now, from flow."))
        #expect(await eventually { tab.hooks.all.contains { $0.contains(#""Stop""#) } })
        #expect(await eventually { run.cautions == [nil] })
        #expect(run.refusals == [[]])
        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(words.contains("agents.reviewer={config_file="))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test(
        "A hook Codex does not know is left out alone, with its words",
        arguments: [
            (#""Notification": [{"hooks": [{"type": "command", "command": "true"}]}]"#, "`hooks.Notification`"),
            (
                #""Stop": [{"hooks": [{"type": "command", "command": "true", "brandNew": 1}]}]"#,
                "`hooks.Stop.hooks.brandNew`"
            ),
            (#""Stop": [{"hooks": [{"type": "dance"}]}]"#, "unknown variant `dance`"),
            (#""Stop": {"hooks": []}"#, "expected a sequence"),
        ]
    )
    func refusedFlow(events: String, words: String) async throws {
        let tab = try await CodexTabStand()
        let good = Self.hook("gate", ["PreToolUse": Self.command("echo no >&2; exit 2")])
        let bad = FlowLine(FlowPlace(agent: .codex, kind: .hook, name: "new"), text: "{\"hooks\": {\(events)}}")
        let role = Self.subagent("reviewer", "brand_new = 1")
        let run = try await tab.start(flows: [try tab.build([good, bad, role])])
        _ = try #require(await run.session)
        run.type("patch a.txt")
        #expect(await run.prints("Edit refused: no"))
        #expect(await eventually { tab.hooks.all.contains { $0.contains(#""Stop""#) } })
        let refusals = try #require(run.refusals.first)
        #expect(refusals.map(\.line) == ["codex/hooks/new", "codex/agents/reviewer.toml"])
        #expect(refusals.first?.answer.contains(words) == true)
        #expect(refusals.last?.answer.hasSuffix("unknown field `brand_new`") == true)
        #expect(
            await eventually {
                run.cautions == [refusals.first.map { .hooksLeftOut(names: ["new"], firstAnswer: $0.answer) }]
            }
        )
        run.type("/exit")
        _ = await run.ends()
        #expect(await run.leavesNothing())
    }

    @Test("Hooks Codex takes one by one but not together are all left out")
    func refusedTogether() async throws {
        let tab = try await CodexTabStand()
        let hooks = ["gate", "ring"].map { Self.hook($0, ["PreToolUse": Self.command("exit 2")]) }
        let run = try await tab.start(flows: [try tab.build(hooks)], environment: ["FAKE_CODEX_MOST_HOOKS": "12"])
        _ = try #require(await run.session)
        run.type("patch a.txt")
        #expect(await run.prints("Edit allowed."))
        #expect(run.refusals == [[FlowRefusal(line: nil, answer: "too many hooks")]])
        #expect(await eventually { run.cautions == [.flowRefused("too many hooks")] })
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("A subagent its server does not start with is left out alone; an event without hooks harms none")
    func refusedSubagent() async throws {
        let tab = try await CodexTabStand()
        let gate = Self.hook("gate", ["PreToolUse": Self.command("echo no >&2; exit 2"), "Stop": "[]"])
        let quiet = Self.hook("quiet", ["Stop": Self.command("true"), "PreCompact": "[]"])
        let loud = Self.hook("loud", ["PreCompact": Self.command("true")])
        let roles = ["enabled", "reviewer"].map { Self.subagent($0, "") }
        let run = try await tab.start(flows: [try tab.build([gate, quiet, loud] + roles)])
        _ = try #require(await run.session)
        run.type("patch a.txt")
        #expect(await run.prints("Edit refused: no"))
        #expect(run.refusals.first?.map(\.line) == ["codex/agents/enabled.toml"])
        #expect(await eventually { run.cautions == [nil] })
        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(words.contains("agents.reviewer=") && !words.contains("agents.enabled="))
        let left = try FileManager.default.contentsOfDirectory(atPath: tab.folder.url.appending(path: "codex").path)
        #expect(!left.contains { $0.hasPrefix("ask.") })
        run.type("/exit")
        _ = await run.ends()
    }

    private static func command(_ command: String) -> String {
        #"[{"hooks": [{"type": "command", "command": \#(JSONText.quoted(command))}]}]"#
    }

    private static func hook(_ name: String, _ events: [String: String], script: String? = nil) -> FlowLine {
        let events = events.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ",")
        return FlowLine(
            FlowPlace(agent: .codex, kind: .hook, name: name),
            text: "{\"hooks\": {\(events)}}",
            files: script.map { [FlowLineFile(path: "check.sh", data: Data($0.utf8), executable: true)] } ?? []
        )
    }

    private static func subagent(_ name: String, _ text: String) -> FlowLine {
        FlowLine(FlowPlace(agent: .codex, kind: .subagent, name: name), text: "name = \"\(name)\"\n\(text)\n")
    }
}
