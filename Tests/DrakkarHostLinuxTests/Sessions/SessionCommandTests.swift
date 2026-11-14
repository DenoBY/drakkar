import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

/// What names a session and starts it: the id its socket is named after, the command line the daemon passes to
/// `drakkar-host session`, and the environment its program gets.
struct SessionCommandTests {
    @Test func aSessionIDIsWhatASocketNameCanHold() {
        #expect(SessionID("0f8c2b9e-4d7a-4e1b-9c3d-5a6b7c8d9e0f") != nil)
        #expect(SessionID("a") != nil)
        #expect(SessionID("") == nil)
        #expect(SessionID(String(repeating: "a", count: SessionID.maximumLength + 1)) == nil)
        #expect(SessionID("0F8C2B9E") == nil)
        #expect(SessionID("../daemon") == nil)
        #expect(SessionID("a.sock") == nil)
        #expect(SessionID("a b") == nil)
    }

    @Test
    func readsTheFolderTheSizeAndTheProgram() throws {
        let command = try #require(
            SessionCommand(arguments: ["abc-1", "--cwd", "/srv/app", "--size", "120x40", "--", "bash", "-l"])
        )
        #expect(command.cwd == "/srv/app")
        #expect(command.size == TerminalSize(cols: 120, rows: 40))
        #expect(command.program == ["bash", "-l"])
        #expect(!command.detach)
        #expect(SessionCommand(arguments: command.arguments) == command)
    }

    @Test
    func refusesWhatItDoesNotTake() {
        #expect(SessionCommand(arguments: ["abc", "--"]) == nil)
        #expect(SessionCommand(arguments: ["ABC", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--cwd", "relative", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--size", "0x10", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--other", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--detach", "--", "sleep", "1"])?.detach == true)
    }

    @Test func theDaemonsCommandLineStartsTheSameSession() throws {
        let id = try #require(SessionID("s1"))
        var command = SessionCommand(
            id: id,
            cwd: "/home/me/project",
            size: TerminalSize(cols: 120, rows: 40),
            program: ["claude", "--resume", "--", "-x"]
        )
        #expect(SessionCommand(arguments: command.arguments) == command)
        command.detach = true
        command.cwd = nil
        #expect(SessionCommand(arguments: command.arguments) == command)
    }

    @Test func aSessionWithoutASizeHasTheClassicTerminals() throws {
        let command = try #require(SessionCommand(arguments: ["s1", "--", "sh"]))
        #expect(command.size == TerminalSize(cols: 80, rows: 24))
        #expect(command.cwd == nil)
        #expect(!command.detach)
        #expect(command.program == ["sh"])
    }

    @Test(arguments: [
        ["s1", "sh"],
        ["s1", "--cwd"],
        ["s1", "--size", "80", "--", "sh"],
        ["s1", "--size", "80x24x1", "--", "sh"],
        ["s1", "--size", "99999x24", "--", "sh"],
    ])
    func aCommandLineItDoesNotTakeStartsNoSession(arguments: [String]) {
        #expect(SessionCommand(arguments: arguments) == nil)
    }

    @Test func theProgramGetsTheUsersOwnAndTheClientsVariablesNotTheDaemons() throws {
        let home = try TempFolder()
        let own = ProcessInfo.processInfo.environment
        let folder = HostFolder(home: home.url.path)
        let made = Self.variables(
            TerminalEnvironment.make(adding: ["PATH": "/opt/agent/bin", "MY": "1"], folder: folder)
        )

        #expect(made["PATH"] == "/opt/agent/bin")
        #expect(made["MY"] == "1")
        #expect(made["HOME"] == own["HOME"])
        #expect(made["COLORTERM"] == "truecolor")
        #expect(made["TERM"] == "xterm-256color")
        #expect(made["TERMINFO_DIRS"] == nil)
        // Such as a stray ANTHROPIC_API_KEY in the shell that started the daemon.
        let daemons = own.keys.filter { !TerminalEnvironment.kept.contains($0) && !made.keys.contains($0) }
        try #require(!daemons.isEmpty)
        let built = Set(made.keys).subtracting(TerminalEnvironment.kept + ["MY", "TERM", "COLORTERM", "TERM_PROGRAM"])
        #expect(built.isEmpty)
    }

    @Test func theProgramGetsGhosttysTerminfoWhenTheHostBroughtIt() throws {
        let home = try TempFolder()
        try home.write("", to: ".drakkar-host/support/terminfo/x/xterm-ghostty")
        let folder = HostFolder(home: home.url.path)
        let made = Self.variables(TerminalEnvironment.make(adding: [:], folder: folder))

        #expect(made["TERM"] == "xterm-ghostty")
        #expect(made["TERMINFO_DIRS"] == folder.path + "/support/terminfo:")
    }

    private static func variables(_ entries: [String]) -> [String: String] {
        Dictionary(
            entries.map { entry in
                let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
            },
            uniquingKeysWith: { $1 }
        )
    }
}
