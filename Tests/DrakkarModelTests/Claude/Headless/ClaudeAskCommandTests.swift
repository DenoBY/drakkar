import DrakkarModel
import Foundation
import Testing

@Suite("Claude ask command")
struct ClaudeAskCommandTests {
    private let session = "08af1bdd-0379-4d6b-afe7-51a697272eaf"
    private let history = "/data/ask-history/0a1b2c3d"
    private let settingsFile = "/data/ask-runs/r1/settings.json"
    private let copy = "/work/sundial"

    private func arguments(_ session: AskSession) throws -> [String] {
        try ClaudeAskCommand.arguments(session: session, history: history, settingsFile: settingsFile)
    }

    private func values(after option: String, in arguments: [String]) -> [String] {
        arguments.indices.dropLast().filter { arguments[$0] == option }.map { arguments[$0 + 1] }
    }

    @Test("A new conversation names its session and gets exactly the read-only set, instructions and history")
    func newSession() throws {
        #expect(
            try arguments(.new(session)) == [
                "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                "--setting-sources", "", "--strict-mcp-config", "--tools", "Read,Grep,Glob,Bash",
                "--allowedTools", "Bash(git blame *)", "--allowedTools", "Bash(git log *)",
                "--allowedTools", "Bash(git show *)",
                "--add-dir", history,
                "--permission-mode", "dontAsk", "--permission-prompts", "none",
                "--settings", settingsFile,
                "--system-prompt-snapshot", "off", "--append-system-prompt",
                ClaudeAskCommand.instructions(history: history),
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
            values(after: "--append-system-prompt", in: resumed) == [ClaudeAskCommand.instructions(history: history)]
        )
        #expect(values(after: "--system-prompt-snapshot", in: resumed) == ["off"])
    }

    @Test("--add-dir, which takes several values, is followed by another option")
    func addDirEndsItsList() throws {
        for session in [AskSession.new(session), .resume(session)] {
            let arguments = try arguments(session)
            let index = try #require(arguments.firstIndex(of: "--add-dir"))
            #expect(arguments[index + 1] == history)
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
            try ClaudeAskCommand.arguments(session: .new(session), history: "-x", settingsFile: settingsFile)
        }
    }

    @Test("The instructions are the four approved lines and the one of the history, word for word")
    func instructions() {
        #expect(
            ClaudeAskCommand.instructions(history: history) == """
                You answer questions about the code in this working copy.
                You cannot edit files: show a change as a snippet.
                Answer first, briefly; expand only when asked.
                Give file paths from the copy root.
                Past sessions of agents in this copy are in /data/ask-history/0a1b2c3d, one text file per session: \
                search them to find why the code is the way it is.
                """
        )
    }

    @Test("The settings keep commands in the sandbox, writing nowhere in the copy and the history")
    func settings() throws {
        let text = try ClaudeAskCommand.settings(copy: copy, history: history)
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(settings["permissions"]?["blockReadsOutsideWorkingDirectories"]?.boolValue == true)
        #expect(settings["permissions"]?["blockWritesOutsideWorkingDirectories"]?.boolValue == true)
        let sandbox = try #require(settings["sandbox"])
        #expect(sandbox["enabled"]?.boolValue == true)
        #expect(sandbox["failIfUnavailable"]?.boolValue == true)
        #expect(sandbox["allowUnsandboxedCommands"]?.boolValue == false)
        #expect(sandbox["autoAllowBashIfSandboxed"]?.boolValue == false)
        #expect(sandbox["filesystem"]?["denyWrite"]?.arrayValue?.compactMap(\.stringValue) == [copy, history])
        #expect(sandbox["filesystem"]?["allowWrite"]?.arrayValue?.isEmpty == true)
        #expect(settings["env"] == nil)
        #expect(!text.contains("\\/"), "plain paths")
    }

    @Test("Drakkar's proxy goes into the settings' env")
    func proxy() throws {
        let proxy = ["HTTPS_PROXY": "http://user:secret@proxy:3128"]
        let text = try ClaudeAskCommand.settings(copy: copy, history: history, env: proxy)
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(settings["env"]?["HTTPS_PROXY"]?.stringValue == "http://user:secret@proxy:3128")
    }

    @Test("A path the sandbox can't name exactly is refused, not run without the sandbox")
    func unusablePaths() {
        for character in ["*", "?", "[", "]", "{", "}", "\"", "\\", "\n", "\u{7}"] {
            #expect(throws: AgentHeadlessRefusal.self, "\(character.debugDescription)") {
                try ClaudeAskCommand.settings(copy: "/work/a\(character)b", history: history)
            }
            #expect(throws: AgentHeadlessRefusal.self, "\(character.debugDescription)") {
                try ClaudeAskCommand.settings(copy: copy, history: "/data/a\(character)b")
            }
        }
    }
}
