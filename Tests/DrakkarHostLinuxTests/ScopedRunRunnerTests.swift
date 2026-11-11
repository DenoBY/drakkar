import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHostLinux

/// The programs of an automation's run on a server, each in a systemd scope of its own.
struct ScopedRunRunnerTests {
    @Test func aProgramStartsInAScopeOfItsOwnThatBecomesIt() {
        var request = ProcessRequest(executable: "claude", arguments: ["-p", "--verbose"], environment: ["A": "1"])
        request.stopsProcessGroup = true
        let scoped = ScopedRunRunner.scoped(request, systemdRun: "/usr/bin/systemd-run")
        #expect(scoped.executable == "/usr/bin/systemd-run")
        let unit = scoped.arguments.first { $0.hasPrefix("--unit=drakkar-automation-") }
        #expect(unit != nil)
        #expect(
            scoped.arguments.filter { $0 != unit } == [
                "--user", "--scope", "--collect", "--quiet", "--", "claude", "-p", "--verbose",
            ]
        )
        #expect(scoped.environment == ["A": "1"] && scoped.stopsProcessGroup)
        let other = ScopedRunRunner.scoped(request, systemdRun: "/usr/bin/systemd-run")
        #expect(other.arguments.first { $0.hasPrefix("--unit=") } != unit)
    }

    @Test func withoutSystemdTheProgramStartsAsItIs() {
        let request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", "true"])
        #expect(ScopedRunRunner.scoped(request, systemdRun: nil) == request)
    }
}
