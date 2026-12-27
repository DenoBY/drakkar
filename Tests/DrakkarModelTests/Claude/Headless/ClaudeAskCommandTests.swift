import DrakkarModel
import Foundation
import Testing

@Suite("Claude ask command")
struct ClaudeAskCommandTests {
    private let session = "08af1bdd-0379-4d6b-afe7-51a697272eaf"
    private let sessions = "/home/dev/.claude/projects/-work-sundial"
    private let settingsFile = "/data/ask-runs/r1/settings.json"
    private let copy = "/work/sundial"

    private func arguments(_ session: AskSession, model: String? = nil) throws -> [String] {
        try ClaudeAskCommand.arguments(session: session, model: model, sessions: sessions, settingsFile: settingsFile)
    }

    private func values(after option: String, in arguments: [String]) -> [String] {
        arguments.indices.dropLast().filter { arguments[$0] == option }.map { arguments[$0 + 1] }
    }

    @Test("A new conversation names its session and gets exactly the read-only set, instructions and sessions")
    func newSession() throws {
        #expect(
            try arguments(.new(session)) == [
                "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                "--setting-sources", "", "--strict-mcp-config", "--tools", "Read,Grep,Glob,Bash",
                "--allowedTools", "Bash(git blame *)", "--allowedTools", "Bash(git log *)",
                "--allowedTools", "Bash(git show *)",
                "--add-dir", sessions,
                "--permission-mode", "dontAsk", "--permission-prompts", "none",
                "--settings", settingsFile,
                "--system-prompt-snapshot", "off", "--append-system-prompt",
                ClaudeAskCommand.instructions(sessions: sessions),
                "--session-id", session,
            ]
        )
    }

    @Test("A follow-up resumes the session with the same set and instructions again")
    func resumedSession() throws {
        let new = try arguments(.new(session))
        let resumed = try arguments(.resume(session))
        #expect(Array(resumed.dropLast(2)) == Array(new.dropLast(2)))
        #expect(Array(resumed.suffix(2)) == ["--resume", session])
        #expect(!resumed.contains("--session-id"))
        #expect(
            values(after: "--append-system-prompt", in: resumed) == [ClaudeAskCommand.instructions(sessions: sessions)]
        )
        #expect(values(after: "--system-prompt-snapshot", in: resumed) == ["off"])
    }

    @Test("The model picked goes to a new session and to a resumed one; a name that reads as an option is refused")
    func model() throws {
        for session in [AskSession.new(session), .resume(session)] {
            #expect(values(after: "--model", in: try arguments(session, model: "haiku")) == ["haiku"])
            #expect(!(try arguments(session).contains("--model")))
            for name in ["", "--settings"] {
                #expect(throws: AgentHeadlessRefusal.self) { try arguments(session, model: name) }
            }
        }
    }

    @Test("--add-dir, which takes several values, is followed by another option")
    func addDirEndsItsList() throws {
        for session in [AskSession.new(session), .resume(session)] {
            let arguments = try arguments(session)
            let index = try #require(arguments.firstIndex(of: "--add-dir"))
            #expect(arguments[index + 1] == sessions)
            #expect(arguments[index + 2].hasPrefix("--"))
        }
    }

    @Test("A session's id that is no UUID is refused, as one that would read as an option")
    func unusableSession() {
        for id in ["--dangerously-skip-permissions", "", "fake", "08af1bdd"] {
            for session in [AskSession.new(id), .resume(id)] {
                #expect(throws: AgentHeadlessRefusal.self) { try arguments(session) }
            }
        }
        #expect(throws: AgentHeadlessRefusal.self) {
            try ClaudeAskCommand.arguments(
                session: .new(session),
                model: nil,
                sessions: "-x",
                settingsFile: settingsFile
            )
        }
    }

    @Test("A copy without past sessions goes without --add-dir and without their line")
    func noSessions() throws {
        let arguments = try ClaudeAskCommand.arguments(
            session: .new(session),
            model: nil,
            sessions: nil,
            settingsFile: settingsFile
        )
        #expect(!arguments.contains("--add-dir"))
        let instructions = ClaudeAskCommand.instructions(sessions: nil)
        #expect(values(after: "--append-system-prompt", in: arguments) == [instructions])
        #expect(instructions.split(separator: "\n").count == 8)
        #expect(!instructions.contains("Past sessions"))
    }

    @Test("The instructions are the approved lines and the one of the past sessions, word for word")
    func instructions() {
        #expect(
            ClaudeAskCommand.instructions(sessions: sessions) == """
                You answer questions about the code in this working copy.
                Reply in the language of the question.
                Start with the direct answer, in 1–5 sentences of plain words. No headings, no retelling of the code, \
                no list of what you checked.
                Stay on what was asked and on the code sent with it. Do not add a review, other problems or advice \
                nobody asked for.
                Give details, steps or a longer explanation only when the user asks for them.
                If the question can be read in two ways, answer the likelier one and say in one line how you read it.
                You cannot edit files: show a change as a short snippet, only when it helps.
                Give file paths from the copy root.
                Past sessions of agents in this copy are in /home/dev/.claude/projects/-work-sundial as JSONL \
                transcripts, one file per session: search them only when asked why the code is the way it is.
                """
        )
    }

    @Test("The settings keep commands in the sandbox, writing nowhere in the copy and its sessions")
    func settings() throws {
        let text = try ClaudeAskCommand.settings(copy: copy, sessions: sessions)
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(settings["permissions"]?["blockReadsOutsideWorkingDirectories"]?.boolValue == true)
        #expect(settings["permissions"]?["blockWritesOutsideWorkingDirectories"]?.boolValue == true)
        let sandbox = try #require(settings["sandbox"])
        #expect(sandbox["enabled"]?.boolValue == true)
        #expect(sandbox["failIfUnavailable"]?.boolValue == true)
        #expect(sandbox["allowUnsandboxedCommands"]?.boolValue == false)
        #expect(sandbox["autoAllowBashIfSandboxed"]?.boolValue == false)
        #expect(sandbox["filesystem"]?["denyWrite"]?.arrayValue?.compactMap(\.stringValue) == [copy, sessions])
        #expect(sandbox["filesystem"]?["allowWrite"]?.arrayValue?.isEmpty == true)
        #expect(settings["env"] == nil)
        #expect(!text.contains("\\/"), "plain paths")
        let without = try JSONDecoder().decode(
            JSONValue.self,
            from: Data(try ClaudeAskCommand.settings(copy: copy, sessions: nil).utf8)
        )
        #expect(without["sandbox"]?["filesystem"]?["denyWrite"]?.arrayValue?.compactMap(\.stringValue) == [copy])
    }

    @Test("Drakkar's proxy goes into the settings' env")
    func proxy() throws {
        let proxy = ["HTTPS_PROXY": "http://user:secret@proxy:3128"]
        let text = try ClaudeAskCommand.settings(copy: copy, sessions: sessions, env: proxy)
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(settings["env"]?["HTTPS_PROXY"]?.stringValue == "http://user:secret@proxy:3128")
    }

    @Test("A path the sandbox can't name exactly is refused, not run without the sandbox")
    func unusablePaths() {
        for character in ["*", "?", "[", "]", "{", "}", "\"", "\\", "\n", "\u{7}"] {
            #expect(throws: AgentHeadlessRefusal.self, "\(character.debugDescription)") {
                try ClaudeAskCommand.settings(copy: "/work/a\(character)b", sessions: sessions)
            }
            #expect(throws: AgentHeadlessRefusal.self, "\(character.debugDescription)") {
                try ClaudeAskCommand.settings(copy: copy, sessions: "/data/a\(character)b")
            }
        }
    }
}
