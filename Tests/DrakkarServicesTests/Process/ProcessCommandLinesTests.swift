import DrakkarHostDarwin
import Foundation
import Testing

@testable import DrakkarServices

@Suite("DarwinProcessTable command lines")
struct ProcessCommandLinesTests {
    let commandLines = DarwinProcessTable()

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

    @Test("Reads a variable of the environment a running process was started with")
    func readsEnvironment() throws {
        let child = Process()
        // macOS hides the environment of Apple's own programs, such as /bin/sleep itself.
        child.executableURL = ResignedSleep.url
        child.arguments = ["30"]
        child.environment = ["DRAKKAR_TOKEN": "abc", "HOME": "/tmp/home"]
        try child.run()
        defer { child.terminate() }
        #expect(commandLines.environmentValue("DRAKKAR_TOKEN", of: child.processIdentifier) == .value("abc"))
        #expect(commandLines.environmentValue("HOME", of: child.processIdentifier) == .value("/tmp/home"))
        #expect(commandLines.environmentValue("PATH", of: child.processIdentifier) == .unset)
        #expect(commandLines.environmentValue("30", of: child.processIdentifier) == .unset)
        #expect(commandLines.environmentValue("HOME", of: Int32.max) == .unreadable)
    }

    @Test(
        "Apple's sleep hides its environment",
        .enabled(if: AppleHidesEnvironments.here, AppleHidesEnvironments.reason)
    )
    func appleHidesEnvironment() throws {
        let apple = Process()
        apple.executableURL = URL(filePath: "/bin/sleep")
        apple.arguments = ["30"]
        apple.environment = ["DRAKKAR_TOKEN": "abc"]
        try apple.run()
        defer { apple.terminate() }
        #expect(commandLines.environmentValue("DRAKKAR_TOKEN", of: apple.processIdentifier) == .unreadable)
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
