import Foundation
import Testing

@testable import DrakkarServices

@Suite("SystemProcessCommandLines")
struct ProcessCommandLinesTests {
    let commandLines = SystemProcessCommandLines()

    @Test("Reads the arguments a running process was started with")
    func readsRunningProcess() throws {
        #expect(commandLines.arguments(of: getpid()) == ProcessInfo.processInfo.arguments)
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        #expect(commandLines.arguments(of: child.processIdentifier) == ["/bin/sleep", "30"])
    }

    @Test("A pid that is not a process reads as nothing")
    func noProcess() {
        #expect(commandLines.arguments(of: 0) == nil)
        #expect(commandLines.arguments(of: -1) == nil)
        #expect(commandLines.arguments(of: Int32.max) == nil)
        #expect(!commandLines.isSessionShell(0))
        #expect(!commandLines.isSessionShell(Int32.max))
    }

    @Test("A session leader counts as the shell; a program it started does not")
    func sessionShell() throws {
        #expect(commandLines.isSessionShell(1))
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        #expect(getsid(child.processIdentifier) != getpid())
        #expect(!commandLines.isSessionShell(child.processIdentifier))
    }
}
