import DrakkarModel
import Testing

@Suite("Claude headless program")
struct ClaudeHeadlessProgramTests {
    @Test("Versions compare number by number", arguments: ["2.1.314", "2.1.1000", "2.2.0", "3.0"])
    func newVersion(version: String) throws {
        try AgentHeadlessProgram.claude.check(version: version, purpose: "automations")
    }

    @Test(
        "A version older than needed or undetermined refuses, naming the version needed",
        arguments: [
            ("2.1.313", AgentHeadlessRefusal.Cause.versionTooOld),
            ("2.0.999", AgentHeadlessRefusal.Cause.versionTooOld),
            ("", AgentHeadlessRefusal.Cause.versionUnknown),
            ("not-a-version", AgentHeadlessRefusal.Cause.versionUnknown),
        ]
    )
    func oldVersion(output: String, cause: AgentHeadlessRefusal.Cause) {
        do {
            try AgentHeadlessProgram.claude.check(
                version: ClaudeHeadlessProgram.version(in: output),
                purpose: "automations"
            )
            Issue.record("\(output) must refuse")
        } catch {
            #expect(error.cause == cause)
            #expect(error.description.contains("2.1.314"))
        }
    }

    @Test("The version is the first word of what --version prints, when it is numbers between dots")
    func version() {
        #expect(ClaudeHeadlessProgram.version(in: "2.1.317 (Claude Code)\n") == "2.1.317")
        #expect(ClaudeHeadlessProgram.version(in: "  2.1\n") == "2.1")
        for output in ["", "2", "v2.1.3", "2.1.x", "Claude Code 2.1.3", "٢.١.٣"] {
            #expect(ClaudeHeadlessProgram.version(in: output) == nil, "\(output)")
        }
    }

    @Test("PATH finds the first claude its folders hold, joined as a path")
    func search() {
        let found = ["/opt/b/claude", "/opt/c/claude"]
        #expect(
            AgentHeadlessProgram.claude.search(path: "/opt/a::/opt/b/:/opt/c", isExecutable: found.contains)
                == "/opt/b/claude"
        )
        #expect(AgentHeadlessProgram.claude.search(path: nil, isExecutable: { _ in true }) == nil)
        #expect(AgentHeadlessProgram.claude.search(path: "/opt/a", isExecutable: found.contains) == nil)
    }

    @Test("A model that could read as an option is refused, as a session in a terminal checks it too")
    func optionLikeModel() throws {
        #expect(try ClaudeHeadlessCommand.checkedModel("haiku") == "haiku")
        for model in ["--help", "-m", ""] {
            let refusal = AgentHeadlessRefusal(
                cause: .unusableValue,
                description: "This model's name can't be used: \(model)"
            )
            #expect(throws: refusal) {
                try ClaudeHeadlessCommand.checkedModel(model)
            }
        }
    }

    @Test("A missing program names the wrong path from Settings, or that none was found")
    func notFound() {
        #expect(
            AgentHeadlessProgram.claude.notFound(configuredPath: "/x/claude")
                == AgentHeadlessRefusal(
                    cause: .programNotFound,
                    description: "Claude Code can't start: /x/claude is not a program. Check Settings or install it."
                )
        )
        #expect(
            AgentHeadlessProgram.claude.notFound(configuredPath: nil).description
                == "Claude Code can't start: claude was not found. Check Settings or install it."
        )
    }
}
