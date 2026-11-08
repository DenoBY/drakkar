import DrakkarModel
import Foundation
import Testing

@Suite("Process arguments")
struct ProcessArgumentsTests {
    /// A `KERN_PROCARGS2` record: argc, the executable path, padding, the arguments, the environment and
    /// the strings the system adds after it.
    private func record(
        _ arguments: [String],
        path: String = "/usr/bin/program",
        count: Int32? = nil,
        environment: [String] = ["HOME=/Users/me"]
    ) -> [UInt8] {
        var bytes = withUnsafeBytes(of: count ?? Int32(arguments.count)) { Array($0) }
        bytes += Array(path.utf8) + [0, 0, 0, 0]
        for argument in arguments { bytes += Array(argument.utf8) + [0] }
        for variable in environment { bytes += Array(variable.utf8) + [0] }
        bytes += [0] + Array("executable_path=/usr/bin/program".utf8) + [0]
        return bytes
    }

    @Test("A variable of the environment is read after the arguments; none at all reads as hidden, not unset")
    func environmentValue() throws {
        let full = record(
            ["tail", "DRAKKAR_TOKEN=argument"],
            environment: ["HOME=/Users/me", "DRAKKAR_TOKEN=abc", "DRAKKAR_TOKEN_OLD=x", "EMPTY="]
        )
        #expect(ProcessArguments.environmentValue("DRAKKAR_TOKEN", in: full) == .value("abc"))
        #expect(ProcessArguments.environmentValue("HOME", in: full) == .value("/Users/me"))
        #expect(ProcessArguments.environmentValue("EMPTY", in: full) == .value(""))
        #expect(ProcessArguments.environmentValue("executable_path", in: full) == .unset)
        #expect(ProcessArguments.environmentValue("DRAKKAR", in: full) == .unset)
        // As macOS gives Apple's own programs: no environment at all is a hidden one.
        let bare = record(["tail"], environment: [])
        #expect(ProcessArguments.environmentValue("HOME", in: bare) == .unreadable)
        // Cut inside `EMPTY=`: what comes before it still reads.
        let empty = try #require(full.firstRange(of: Array("EMPTY=".utf8)))
        let cut = Array(full.prefix(empty.lowerBound + 3))
        #expect(ProcessArguments.environmentValue("EMPTY", in: cut) == .unreadable)
        #expect(ProcessArguments.environmentValue("DRAKKAR_TOKEN", in: cut) == .value("abc"))
        #expect(ProcessArguments.environmentValue("HOME", in: []) == .unreadable)
    }

    @Test("The arguments are read after the executable path and its padding, without the environment")
    func parsesArguments() {
        let nvim = record(["/opt/homebrew/bin/nvim", "src/main.py"], path: "/opt/homebrew/bin/nvim")
        let parsed = ProcessArguments.parse(nvim)
        #expect(parsed == ["/opt/homebrew/bin/nvim", "src/main.py"])
        #expect(ProcessArguments.parse(record(["npm", "run", "dev"])) == ["npm", "run", "dev"])
    }

    @Test("A record cut short, without arguments or empty reads as nothing")
    func badRecords() throws {
        #expect(ProcessArguments.parse([]) == nil)
        #expect(ProcessArguments.parse([1, 0]) == nil)
        #expect(ProcessArguments.parse(record([], count: 0)) == nil)
        let full = record(["sleep", "300"], count: 2)
        // Cut inside the last argument.
        let last = try #require(full.firstRange(of: Array("300".utf8)))
        let cut = Array(full.prefix(last.lowerBound + 2))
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
