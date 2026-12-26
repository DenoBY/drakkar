import DrakkarModel
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

@Suite("Claude locator")
struct ClaudeLocatorTests {
    private let home = URL(filePath: "/Users/dev", directoryHint: .isDirectory)

    private func locator(
        executables: Set<String>,
        shellOutput: String = "",
        runner: FakeProcessRunner? = nil
    ) -> (LoginShellAgentLocator, FakeProcessRunner) {
        let runner = runner ?? FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data(shellOutput.utf8)) }
        let locator = LoginShellAgentLocator.claude(runner: runner, home: home) { executables.contains($0) }
        return (locator, runner)
    }

    @Test("The path from Settings wins and the shell is not asked")
    func configuredPath() async {
        let (locator, runner) = locator(executables: ["/opt/claude"])
        #expect(await locator.locate(configuredPath: "/opt/claude") == .found(URL(filePath: "/opt/claude")))
        #expect(runner.requests.isEmpty)
    }

    @Test("A wrong path from Settings is reported, not replaced")
    func wrongConfiguredPath() async {
        let (locator, _) = locator(executables: ["/usr/local/bin/claude"])
        #expect(await locator.locate(configuredPath: "/nowhere/claude") == .notFound(configuredPath: "/nowhere/claude"))
    }

    @Test("Without a setting the login shell is asked; banners before the path are skipped")
    func loginShell() async throws {
        let (locator, runner) = locator(
            executables: ["/Users/dev/.local/bin/claude"],
            shellOutput: "Welcome back!\n/Users/dev/.local/bin/claude\n"
        )
        #expect(await locator.locate(configuredPath: nil) == .found(URL(filePath: "/Users/dev/.local/bin/claude")))
        let request = try #require(runner.requests.first)
        #expect(request.executable == "/bin/zsh")
        #expect(request.arguments == ["-l", "-c", "command -v claude"])
        #expect(request.timeout != nil)
    }

    @Test("The lookup is cached until forget()")
    func cached() async {
        let (locator, runner) = locator(
            executables: ["/opt/homebrew/bin/claude"],
            shellOutput: "/opt/homebrew/bin/claude\n"
        )
        _ = await locator.locate(configuredPath: nil)
        _ = await locator.locate(configuredPath: "")
        #expect(runner.requests.count == 1)
        await locator.forget()
        _ = await locator.locate(configuredPath: nil)
        #expect(runner.requests.count == 2)
    }

    @Test("A lookup that found nothing is not cached: claude installed later is found")
    func notFoundIsNotCached() async {
        let installed = Mutex(false)
        let runner = FakeProcessRunner { _ in
            let output = installed.withLock { $0 } ? "/opt/homebrew/bin/claude\n" : ""
            return ProcessResult(status: 0, stdout: Data(output.utf8))
        }
        let locator = LoginShellAgentLocator.claude(runner: runner, home: home) { path in
            installed.withLock { $0 } && path == "/opt/homebrew/bin/claude"
        }
        #expect(await locator.locate(configuredPath: nil) == .notFound(configuredPath: nil))
        installed.withLock { $0 = true }
        #expect(await locator.locate(configuredPath: nil) == .found(URL(filePath: "/opt/homebrew/bin/claude")))
    }

    @Test("When the shell does not know claude, the usual install folders are tried")
    func knownFolders() async {
        let (locator, _) = locator(executables: ["/Users/dev/.local/bin/claude"], shellOutput: "claude not found\n")
        #expect(await locator.locate(configuredPath: nil) == .found(URL(filePath: "/Users/dev/.local/bin/claude")))
    }

    @Test("A failing shell and empty folders mean not found")
    func notFound() async {
        let runner = FakeProcessRunner { request in throw ProcessError.timedOut(executable: request.executable) }
        let (locator, _) = locator(executables: [], runner: runner)
        #expect(await locator.locate(configuredPath: nil) == .notFound(configuredPath: nil))
    }

    @Test("The version is the first word of claude --version")
    func version() async throws {
        let (locator, runner) = locator(executables: [], shellOutput: "2.1.303 (Claude Code)\n")
        #expect(await locator.version(of: URL(filePath: "/opt/claude")) == "2.1.303")
        let request = try #require(runner.requests.first)
        #expect(request.executable == "/opt/claude")
        #expect(request.arguments == ["--version"])
        #expect(request.timeout == .seconds(5))
    }

    @Test("Output that does not start with a version, a failed run or a timeout give no version")
    func noVersion() async {
        for output in ["", "claude: command not found\n", "v2.1.303\n", "2\n", "2.1.x (Claude Code)\n"] {
            let (locator, _) = locator(executables: [], shellOutput: output)
            #expect(await locator.version(of: URL(filePath: "/opt/claude")) == nil, "\(output)")
        }
        let failed = FakeProcessRunner { _ in ProcessResult(status: 1, stdout: Data("2.1.303\n".utf8)) }
        #expect(await locator(executables: [], runner: failed).0.version(of: URL(filePath: "/opt/claude")) == nil)
        let timedOut = FakeProcessRunner { request in throw ProcessError.timedOut(executable: request.executable) }
        #expect(await locator(executables: [], runner: timedOut).0.version(of: URL(filePath: "/opt/claude")) == nil)
    }
}
