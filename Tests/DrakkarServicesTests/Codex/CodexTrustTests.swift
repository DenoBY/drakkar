import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Trust of a Codex tab", .serialized)
struct CodexTrustTests {
    private static let question = "Trust this folder?"

    @Test(
        "Each key answers, Codex keeps the answer, and the tab already runs with it",
        arguments: [
            ("1", "trusted"), ("2", "untrusted"), ("\r", "trusted"), ("\u{1B}", "untrusted"),
        ]
    )
    func answers(key: String, level: String) async throws {
        let stand = try await TrustStand()
        let folder = try stand.tab.folder.folder("a project")
        let run = try await stand.start(in: folder)
        #expect(await run.prints("2. Continue without trust"))
        #expect(run.output.contains("a project"))
        #expect(await eventually { run.questionsAndNilOnceAnswered == [Self.question] })
        run.press(key)
        _ = try #require(await run.session)
        #expect(run.questionsAndNilOnceAnswered == [Self.question, nil])
        run.type("trust")
        #expect(await run.prints("Trust: \(level)"))
        #expect(stand.kept == [TrustStand.path(folder): level])
        run.type("/exit")
        _ = await run.ends()
        #expect(await run.leavesNothing())

        let again = try await stand.start(in: folder)
        _ = try #require(await again.session)
        #expect(!again.output.contains(Self.question) && again.questionsAndNilOnceAnswered.isEmpty)
        again.type("/exit")
        _ = await again.ends()
    }

    @Test(
        "A project's skill that sets up servers comes only with trust",
        arguments: [("1", ".claude/skills\r\n"), ("2", ".claude/skills/plan\r\n")]
    )
    func skills(key: String, given: String) async throws {
        let stand = try await TrustStand()
        let folder = try stand.tab.folder.folder("p")
        try stand.tab.folder.write("Plans.", to: "p/.claude/skills/plan/SKILL.md")
        try stand.tab.folder.write("Tidies.", to: "p/.claude/skills/tidy/SKILL.md")
        try stand.tab.folder.write("dependencies:\n  tools: []\n", to: "p/.claude/skills/tidy/agents/openai.yaml")
        let run = try await stand.start(in: folder)
        #expect(await run.prints("2. Continue without trust"))
        run.press(key)
        _ = try #require(await run.session)
        #expect(
            await eventually {
                run.type("skills")
                return run.output.contains(given)
            }
        )
        #expect(!run.output.contains(".claude/skills/tidy"))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("The arrows move the choice, and what was typed before the question does not answer it")
    func arrows() async throws {
        let stand = try await TrustStand()
        let folder = try stand.tab.folder.folder("p")
        let run = try await stand.start(in: folder)
        run.press("\r")
        #expect(await run.prints("› 1. Trust and continue"))
        run.press("\u{1B}[B")
        #expect(await run.prints("› 2. Continue without trust"))
        #expect(stand.kept.isEmpty)
        run.press("\r")
        _ = try #require(await run.session)
        #expect(stand.kept == [TrustStand.path(folder): "untrusted"])
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("The end of a pasted text is no key", arguments: ["0123456789abcdef1", "0123456789abcdef\r"])
    func pasted(text: String) async throws {
        let stand = try await TrustStand()
        let run = try await stand.start(in: stand.tab.folder.folder("p"))
        #expect(await run.prints("2. Continue without trust"))
        run.press(text)
        try await Task.sleep(for: .milliseconds(600))
        #expect(stand.kept.isEmpty && !run.output.contains("Fake codex"))
        run.press("2")
        _ = try #require(await run.session)
        #expect(stand.kept.values.first == "untrusted")
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("Settings of the project that Codex can't read are told apart from an answer it did not keep")
    func unreadable() async throws {
        let stand = try await TrustStand()
        let folder = try stand.tab.folder.folder("p")
        try stand.tab.folder.write("not toml", to: "p/.codex/config.toml")
        let run = try await stand.start(in: folder)
        #expect(await run.prints("2. Continue without trust"))
        run.press("1")
        #expect(await run.prints("Codex saved your answer, but can't read the .codex settings of this folder."))
        #expect(stand.kept == [TrustStand.path(folder): "trusted"])
        _ = try #require(await run.session)
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("The path reaches Codex's settings and the terminal as it is", arguments: [#"q"uo'te \ .b"#, "папка й $x"])
    func paths(name: String) async throws {
        let stand = try await TrustStand()
        let folder = try stand.tab.folder.folder(name)
        let link = stand.tab.folder.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let run = try await stand.start(in: link)
        #expect(await run.prints(TrustStand.path(folder)))
        #expect(await run.prints("2. Continue without trust"))
        run.press("1")
        _ = try #require(await run.session)
        #expect(stand.kept == [TrustStand.path(folder): "trusted"])
        run.type("trust")
        #expect(await run.prints("Trust: trusted"))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("A path that would not show as it is gets no question and no trust", arguments: ["a\u{9B}2Jb", "a\u{202E}b"])
    func hiddenPath(name: String) async throws {
        let stand = try await TrustStand()
        let run = try await stand.start(in: stand.tab.folder.folder(name))
        _ = try #require(await run.session)
        #expect(run.output.contains("Codex runs without trust here"))
        #expect(!run.output.contains(Self.question) && stand.kept.isEmpty)
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("A worktree asks about the main folder, and the next one has its answer")
    func worktrees() async throws {
        let stand = try await TrustStand()
        let main = try stand.tab.folder.folder("main")
        for words in [
            ["init", "-q"], ["commit", "-q", "--allow-empty", "-m", "x"],
            ["worktree", "add", "-q", "../ws-1"], ["worktree", "add", "-q", "../ws-2"],
        ] {
            try await TempRepository.git(words, in: main)
        }
        let first = try await stand.start(in: main.deletingLastPathComponent().appending(path: "ws-1"))
        #expect(await first.prints("2. Continue without trust"))
        first.press("1")
        _ = try #require(await first.session)
        #expect(stand.kept == [TrustStand.path(main): "trusted"])
        first.type("/exit")
        _ = await first.ends()

        let second = try await stand.start(in: main.deletingLastPathComponent().appending(path: "ws-2"), asks: false)
        _ = try #require(await second.session)
        second.type("trust")
        #expect(await second.prints("Trust: trusted"))
        second.type("/exit")
        _ = await second.ends()
    }

    @Test("A workspace of a folder of several repositories goes by the answer about that folder")
    func groups() async throws {
        let stand = try await TrustStand()
        let project = try stand.tab.folder.folder("several")
        for name in ["ws-1", "ws-2"] {
            let run = try await stand.start(in: stand.tab.folder.folder(name), project: project)
            if name == "ws-1" {
                #expect(await run.prints("2. Continue without trust"))
                run.press("1")
            }
            _ = try #require(await run.session)
            run.type("trust")
            #expect(await run.prints("Trust: trusted"))
            #expect(run.questionsAndNilOnceAnswered.isEmpty == (name == "ws-2"))
            run.type("/exit")
            _ = await run.ends()
        }
        #expect(stand.kept == [TrustStand.path(project): "trusted"])
    }

    @Test("A start that may not ask goes on without trust")
    func noQuestion() async throws {
        let stand = try await TrustStand()
        let run = try await stand.start(in: stand.tab.folder.folder("p"), asks: false)
        _ = try #require(await run.session)
        run.type("trust")
        #expect(await run.prints("Trust: not asked"))
        #expect(!run.output.contains(Self.question) && run.questionsAndNilOnceAnswered.isEmpty && stand.kept.isEmpty)
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("An answer Codex did not keep leaves the tab without trust, and it says so")
    func unsaved() async throws {
        let stand = try await TrustStand(keepsAnswers: false)
        let run = try await stand.start(in: stand.tab.folder.folder("p"))
        #expect(await run.prints("2. Continue without trust"))
        run.press("1")
        _ = try #require(await run.session)
        #expect(run.output.contains("Codex didn't save your answer"))
        run.type("trust")
        #expect(await run.prints("Trust: not asked"))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("A tab that ends at the question leaves nothing", arguments: ["Ctrl-C", "closed"])
    func ended(how: String) async throws {
        let stand = try await TrustStand()
        let run = try await stand.start(in: stand.tab.folder.folder("p"))
        #expect(await run.prints("2. Continue without trust"))
        #expect(await eventually { run.questionsAndNilOnceAnswered == [Self.question] })
        if how == "closed" { kill(run.processID, SIGKILL) } else { run.press("\u{3}") }
        _ = await run.ends()
        #expect(await run.leavesNothing())
        #expect(await eventually { run.questionsAndNilOnceAnswered == [Self.question, nil] })
        #expect(stand.kept.isEmpty)
        let tabs = stand.tab.folder.url.appending(path: "codex/tabs").path
        #expect(await eventually { (try? FileManager.default.contentsOfDirectory(atPath: tabs)) == [] })
    }

    @Test("What Codex tells of the user's settings stays out of the terminal and Drakkar's folder")
    func secrets() async throws {
        let stand = try await TrustStand()
        let run = try await stand.start(in: stand.tab.folder.folder("p"))
        #expect(await run.prints("2. Continue without trust"))
        run.press("1")
        _ = try #require(await run.session)
        #expect(!run.output.contains("users-own-key"))
        let kept = FileManager.default.enumerator(at: stand.tab.folder.url, includingPropertiesForKeys: nil)
        while let file = kept?.nextObject() as? URL {
            #expect((try? String(contentsOf: file, encoding: .utf8))?.contains("users-own-key") != true)
        }
        run.type("/exit")
        _ = await run.ends()
    }
}

private struct TrustStand {
    let tab: CodexTabStand
    private let home: URL

    init(keepsAnswers: Bool = true) async throws {
        tab = try await CodexTabStand()
        home = try tab.folder.folder("home")
        let answers = try tab.folder.write("{}", to: "home/fake-trust.json")
        if !keepsAnswers {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: answers.path)
        }
    }

    var kept: [String: String] {
        (try? Data(contentsOf: home.appending(path: "fake-trust.json")))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    static func path(_ folder: URL) -> String { PathKey.real(folder) }

    func start(in folder: URL, project: URL? = nil, asks: Bool = true) async throws -> CodexTabRun {
        var environment = ["CODEX_HOME": home.path(percentEncoded: false)]
        environment[WorkspaceEnvironment.groupProject] = project.map(PathKey.plain)
        return try await tab.start(
            in: folder,
            asksTrust: asks,
            environment: environment,
            inTerminal: true
        )
    }
}
