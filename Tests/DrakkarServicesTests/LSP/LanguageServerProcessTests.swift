import Darwin
import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

/// A Python process that ignores SIGTERM and says so once the handler is installed.
private let ignoresTerm = [
    "-c",
    "import signal, sys, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); "
        + "sys.stdout.write('ready\\n'); sys.stdout.flush(); time.sleep(60)",
]

/// Polls `condition` until it holds or `timeout` passes.
private func eventually(timeout: Duration = .seconds(5), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
}

/// Whether the child is gone: reaped by Foundation already, or a zombie reaped here.
private func hasExited(_ pid: Int32) -> Bool {
    var status: Int32 = 0
    return waitpid(pid, &status, WNOHANG) != 0
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct LanguageServerProcessTests {
    private func startStubborn() async throws -> LanguageServerProcess {
        let locator = LanguageServerLocator.standard()
        let python = try #require(locator.executable(named: "python3"))
        let process = try LanguageServerProcess(
            executable: python,
            arguments: ignoresTerm,
            directory: NSTemporaryDirectory(),
            environment: locator.serverEnvironment(),
            killGrace: .milliseconds(400)
        )
        var output = process.incoming.makeAsyncIterator()
        _ = await output.next()
        return process
    }

    @Test("A server ignoring SIGTERM is killed after the grace period")
    func terminateEscalates() async throws {
        let process = try await startStubborn()
        await process.terminate()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await process.isRunning(), "SIGTERM alone must not stop it")
        #expect(await eventually { await !process.isRunning() })
    }

    @Test("Stderr without newlines keeps only the end of its line")
    func stderrLineIsBounded() async throws {
        let locator = LanguageServerLocator.standard()
        let python = try #require(locator.executable(named: "python3"))
        let process = try LanguageServerProcess(
            executable: python,
            arguments: ["-c", "import sys; sys.stderr.write('\\u00e9' * 300000 + 'end'); sys.stderr.flush()"],
            directory: NSTemporaryDirectory(),
            environment: locator.serverEnvironment()
        )
        let tail = await process.stderrTail(waitingUpTo: .seconds(10))
        // Two bytes a character: the kept end starts on one, never inside it.
        #expect(tail.hasSuffix("\u{E9}end"))
        #expect(tail.utf8.count <= OutputTail.lineByteLimit)
        #expect(tail.unicodeScalars.dropLast(3).allSatisfy { $0 == "\u{E9}" })
    }

    @Test("A server dropped without stop is terminated and then killed")
    func deinitEscalates() async throws {
        var process: LanguageServerProcess? = try await startStubborn()
        let pid = try #require(process?.processIdentifier)
        process = nil
        try await Task.sleep(for: .milliseconds(150))
        #expect(kill(pid, 0) == 0, "SIGTERM alone must not stop it")
        #expect(await eventually { hasExited(pid) })
    }
}
