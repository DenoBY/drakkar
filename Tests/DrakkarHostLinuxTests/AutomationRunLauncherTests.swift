import Foundation
import Testing

@testable import DrakkarHostLinux

/// The process of an automation's run on a server, in a systemd scope of its own.
struct AutomationRunLauncherTests {
    @Test func aRunStartsInAScopeNamedByItThatBecomesItsProcess() throws {
        let run = try #require(UUID(uuidString: "6F1C1A52-0B7E-4C43-9A8D-3F1E2D4C5B6A"))
        let arguments = AutomationRunLauncher.arguments(
            program: "/home/u/.drakkar-host/bin/b/drakkar-host",
            run: run,
            systemdRun: "/usr/bin/systemd-run"
        )
        #expect(
            arguments == [
                "/usr/bin/systemd-run", "--user", "--scope", "--collect", "--quiet",
                "--unit=drakkar-automation-6f1c1a52-0b7e-4c43-9a8d-3f1e2d4c5b6a", "--",
                "/home/u/.drakkar-host/bin/b/drakkar-host", "automation-run", "--run",
                "6f1c1a52-0b7e-4c43-9a8d-3f1e2d4c5b6a",
            ]
        )
    }

    @Test func withoutSystemdTheRunStartsAsItIs() throws {
        let run = try #require(UUID(uuidString: "6F1C1A52-0B7E-4C43-9A8D-3F1E2D4C5B6A"))
        let arguments = AutomationRunLauncher.arguments(program: "/bin/dh", run: run, systemdRun: nil)
        #expect(arguments == ["/bin/dh", "automation-run", "--run", "6f1c1a52-0b7e-4c43-9a8d-3f1e2d4c5b6a"])
    }
}
