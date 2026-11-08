import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

private let testSession = "1b6e0001-4c2d-4e8f-9a1b-2c3d4e5f6a7b"

private let root = "/Users/dev/Projects/sundial"
private let home = "/Users/dev"

private func ask(_ tool: String, _ input: String? = nil) throws -> AgentAsk? {
    let toolInput = input.map { #","tool_input":\#($0)"# } ?? ""
    let json =
        #"{"session_id":"\#(testSession)","hook_event_name":"PermissionRequest","tool_name":"\#(tool)"\#(toolInput)}"#
    return try ClaudeHookEvent(json: Data(json.utf8)).ask?.ask(root: root, home: home)
}

@Suite("What an agent asks")
struct AgentAskTests {
    @Test("Reads the questions, command, path, address and query of tool_input; skips odd shapes")
    func toolInput() throws {
        let json = #"""
            {"session_id":"\#(testSession)","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion",
             "tool_input":{"questions":[{"question":"Which database?","header":"DB","options":[]},7,{"header":"x"},
             {"question":"Run it now?"}],"command":"ls","notebook_path":"/n.ipynb","url":"https://a.b","query":"q"}}
            """#
        let input = try #require(try ClaudeHookEvent(json: Data(json.utf8)).toolInput)
        #expect(input.questions == ["Which database?", "Run it now?"])
        #expect(input.command == "ls")
        #expect(input.filePath == "/n.ipynb")
        #expect(input.url == "https://a.b")
        #expect(input.query == "q")
        let odd = try ClaudeHookEvent(
            json: Data(#"{"session_id":"\#(testSession)","hook_event_name":"PreToolUse","tool_input":"x"}"#.utf8)
        )
        #expect(odd.toolInput == nil)
        #expect(odd.ask?.ask(root: root, home: home) == nil)
    }

    @Test("A question: the first one, and how many more")
    func question() throws {
        let multiline = #"{"questions":[{"question":"Which database\nshould the tests use?"}]}"#
        let one = try #require(try ask("AskUserQuestion", multiline))
        #expect(one.line == "Asks you · Which database should the tests use?")
        #expect(!one.isCode)
        let three = try #require(
            try ask(
                "AskUserQuestion",
                #"{"questions":[{"question":"Which database?"},{"question":"B?"},{"question":"C?"}]}"#
            )
        )
        #expect(three.summary == "Which database? +2")
        #expect(three.line == "Asks you · Which database? +2")
        #expect(try ask("AskUserQuestion", #"{"questions":[]}"#)?.line == "Asks to use · AskUserQuestion")
        #expect(try ask("ExitPlanMode", ##"{"plan":"# Plan\nStep one"}"##)?.line == "Asks you · Approve the plan?")
    }

    @Test("A long question is cut at a word within 140 characters")
    func longQuestion() throws {
        let long =
            "The migration renames the sessions table, and the daemon on staging still reads the old name. "
            + "Should I add a compatibility view for one release, or update the daemon in the same change?"
        let asked = try #require(try ask("AskUserQuestion", #"{"questions":[{"question":"\#(long)"}]}"#))
        #expect(asked.subject.hasSuffix("for one…"))
        #expect(asked.subject.count <= AgentAsk.subjectLimit + 1)
        #expect(long.hasPrefix(String(asked.subject.dropLast())))
    }

    @Test("A command: its first line that runs something, without cd into the workspace and variables set before it")
    func command() throws {
        let input = #"{"command":"python3 -m pytest -x\necho done","description":"Run the tests"}"#
        let run = try #require(try ask("Bash", input))
        #expect(run.line == "Asks to run · python3 -m pytest -x")
        #expect(run.isCode)
        #expect(try ask("Bash", #"{"command":"cd \#(root) && swift test"}"#)?.subject == "swift test")
        #expect(try ask("Bash", #"{"command":"cd \"\#(root)/\" &&  make"}"#)?.subject == "make")
        #expect(try ask("Bash", #"{"command":"cd \#(root)2 && make"}"#)?.subject == "cd \(root)2 && make")
        #expect(try ask("Bash", #"{"command":"cd /tmp && make"}"#)?.subject == "cd /tmp && make")
        #expect(try ask("Bash", #"{"command":"S=/tmp/claude/scratchpad; cd \#(root) && make"}"#)?.subject == "make")
        #expect(try ask("Bash", #"{"command":"export A=\"b c\" && B=$(pwd) && ls $A"}"#)?.subject == "ls $A")
        #expect(try ask("Bash", #"{"command":"S=/tmp/claude/scratchpad\ncat $S/log"}"#)?.subject == "cat $S/log")
        #expect(try ask("Bash", #"{"command":"FOO=1 make"}"#)?.subject == "FOO=1 make")
        #expect(try ask("Bash", #"{"command":"S=/tmp/x"}"#)?.subject == "S=/tmp/x")
        #expect(try ask("Bash", #"{"command":"\n  \n"}"#)?.line == "Asks to use · Bash")
    }

    @Test("A path from the workspace's folder, or from home with ~")
    func paths() throws {
        #expect(try ask("Edit", #"{"file_path":"\#(root)/daemon/conn.py"}"#)?.line == "Asks to edit · daemon/conn.py")
        #expect(try ask("MultiEdit", #"{"file_path":"\#(root)/a/../b.py"}"#)?.subject == "b.py")
        #expect(try ask("NotebookEdit", #"{"notebook_path":"\#(root)/n.ipynb"}"#)?.line == "Asks to edit · n.ipynb")
        let write = try ask("Write", #"{"file_path":"\#(root)/docs/ring.md","content":"x"}"#)
        #expect(write?.line == "Asks to write · docs/ring.md")
        #expect(try ask("Read", #"{"file_path":"\#(home)/.ssh/config"}"#)?.line == "Asks to read · ~/.ssh/config")
        #expect(try ask("Read", #"{"file_path":"/private/etc/hosts"}"#)?.subject == "/etc/hosts")
        #expect(try ask("Read", #"{"file_path":"/private/etc/no-such-file"}"#)?.subject == "/etc/no-such-file")
        #expect(try ask("Read", #"{"file_path":"/private/Users/x"}"#)?.subject == "/private/Users/x")
        #expect(try ask("Edit", #"{"old_string":"a"}"#)?.line == "Asks to use · Edit")
    }

    @Test("An address without https://, a query, an MCP tool by server and name, others by name")
    func others() throws {
        let address = #"{"url":"https://docs.python.org/3/library/asyncio.html","prompt":"p"}"#
        let fetch = try #require(try ask("WebFetch", address))
        #expect(fetch.line == "Asks to fetch · docs.python.org/3/library/asyncio.html")
        #expect(try ask("WebFetch", #"{"url":"http://localhost:8080"}"#)?.subject == "http://localhost:8080")
        let search = try #require(try ask("WebSearch", #"{"query":"libghostty resize surface"}"#))
        #expect(search.line == "Asks to search · libghostty resize surface")
        #expect(!search.isCode)
        let mcp = try #require(try ask("mcp__drakkar__create_workspaces", #"{"workspaces":[]}"#))
        #expect(mcp.line == "Asks to use · drakkar › create_workspaces")
        #expect(mcp.isCode)
        #expect(try ask("NotebookRead")?.line == "Asks to use · NotebookRead")
        #expect(try ask("Bash")?.line == "Asks to use · Bash")
        let none = try ClaudeHookEvent(
            json: Data(#"{"session_id":"\#(testSession)","hook_event_name":"Elicitation"}"#.utf8)
        )
        #expect(none.ask?.ask(root: root, home: home) == nil)
    }
}
