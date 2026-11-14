import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

@Suite(.hangGuard)
struct SSHProcessTests {
    @Test func reasonWrittenAfterTheExitIsKept() async throws {
        // The exit comes first; what explains it reaches stderr a moment later.
        let process = try SSHProcess(
            executable: "/bin/sh",
            arguments: ["-c", "(sleep 0.3; echo 'Connection refused' >&2) & exit 255"],
            environment: ProcessInfo.processInfo.environment,
            stdio: true
        )
        #expect(await process.status() == 255)
        #expect(await process.stderrText(waitingUpTo: .seconds(30)) == "Connection refused\n")
    }

    @Test func stderrHeldOpenIsNotWaitedForPastTheLimit() async throws {
        let process = try SSHProcess(
            executable: "/bin/sh",
            arguments: ["-c", "echo early >&2; (sleep 2) & exit 1"],
            environment: ProcessInfo.processInfo.environment,
            stdio: true
        )
        #expect(await process.status() == 1)
        #expect(await process.stderrText(waitingUpTo: .milliseconds(300)) == "early\n")
    }
}
