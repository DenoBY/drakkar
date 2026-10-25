import DrakkarCore
import Foundation
import Testing

@Suite("Process arguments")
struct ProcessArgumentsTests {
    /// A `KERN_PROCARGS2` record: argc, the executable path, padding, the arguments, the environment.
    private func record(_ arguments: [String], path: String = "/usr/bin/program", count: Int32? = nil) -> [UInt8] {
        var bytes = withUnsafeBytes(of: count ?? Int32(arguments.count)) { Array($0) }
        bytes += Array(path.utf8) + [0, 0, 0, 0]
        for argument in arguments { bytes += Array(argument.utf8) + [0] }
        bytes += Array("HOME=/Users/me".utf8) + [0, 0]
        return bytes
    }

    @Test("The arguments are read after the executable path and its padding, without the environment")
    func parsesArguments() {
        let nvim = record(["/opt/homebrew/bin/nvim", "src/main.py"], path: "/opt/homebrew/bin/nvim")
        let parsed = ProcessArguments.parse(nvim)
        #expect(parsed == ["/opt/homebrew/bin/nvim", "src/main.py"])
        #expect(ProcessArguments.parse(record(["npm", "run", "dev"])) == ["npm", "run", "dev"])
    }

    @Test("A record cut short, without arguments or empty reads as nothing")
    func badRecords() {
        #expect(ProcessArguments.parse([]) == nil)
        #expect(ProcessArguments.parse([1, 0]) == nil)
        #expect(ProcessArguments.parse(record([], count: 0)) == nil)
        let full = record(["sleep", "300"], count: 2)
        let cut = Array(full.prefix(full.count - "HOME=/Users/me".utf8.count - 2 - 2))
        #expect(ProcessArguments.parse(cut) == nil)
    }

    @Test("The command line drops the program's folder and keeps the arguments")
    func commandLine() {
        #expect(ProcessArguments.commandLine(["/opt/homebrew/bin/nvim", "src/main.py"]) == "nvim src/main.py")
        #expect(ProcessArguments.commandLine(["npm", "run", "dev"]) == "npm run dev")
        let script = ProcessArguments.commandLine(["python3", "-c", "print(1)\nprint(2)"])
        #expect(script == "python3 -c print(1) print(2)")
        #expect(ProcessArguments.commandLine([]) == nil)
        #expect(ProcessArguments.commandLine([""]) == nil)
    }

    @Test("The program name is argv[0] without its folder or a login shell's dash")
    func programName() {
        let claude = ["-/Users/me/.local/bin/claude", "--session-id", "1"]
        #expect(ProcessArguments.programName(claude) == "claude")
        #expect(ProcessArguments.programName(["ugrep", "-E", "FAIL"]) == "ugrep")
        #expect(ProcessArguments.programName(["-zsh"]) == "zsh")
        #expect(ProcessArguments.programName([]) == nil)
        #expect(ProcessArguments.programName(["-"]) == nil)
    }

    @Test("A title written over argv[0] keeps its words on one line within the limit")
    func programTitle() throws {
        let npm = ["npm run dev -- --dir ./src/app"]
        #expect(ProcessArguments.programName(npm) == "npm run dev -- --dir ./src/app")
        #expect(ProcessArguments.programName(["/usr/local/bin/node server.js"]) == "node server.js")
        #expect(ProcessArguments.programName(["worker\nqueue  mail"]) == "worker queue  mail")
        let long = try #require(ProcessArguments.programName(["tsc " + String(repeating: "a", count: 100)]))
        #expect(long.count == ProcessArguments.displayLimit)
        #expect(long.hasPrefix("tsc aaa"))
        #expect(long.hasSuffix("…"))
    }

    @Test("A long command line ends in an ellipsis within the limit")
    func longCommandLine() throws {
        let line = try #require(ProcessArguments.commandLine(["/bin/tail", "-f", String(repeating: "a", count: 100)]))
        #expect(line.count == ProcessArguments.displayLimit)
        #expect(line.hasPrefix("tail -f aaa"))
        #expect(line.hasSuffix("…"))
        #expect(ProcessArguments.commandLine(["tail", "-f", "log"], limit: 8) == "tail -f…")
    }
}
