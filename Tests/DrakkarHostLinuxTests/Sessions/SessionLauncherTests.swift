import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

@Suite(.hangGuard)
struct SessionLauncherTests {
    @Test func aHungSessionIsKilledWithEveryProcessOfItsScope() async throws {
        let folder = try TempFolder()
        let calls = folder.url.appending(path: "systemctl.log").path(percentEncoded: false)
        let systemctl = try folder.writeProgram("#!/bin/sh\necho \"$*\" >> '\(calls)'\n", to: "systemctl")
        let ready = folder.url.appending(path: "ready").path(percentEncoded: false)
        let process = try Spawn.start(
            ["/bin/sh", "-c", #"trap '' TERM; : > "$0"; while :; do sleep 0.1; done"#, ready]
        )
        #expect(await eventually { FileManager.default.fileExists(atPath: ready) })

        await SessionLauncher.stop(
            SessionLauncher.Started(process: process, scope: "drakkar-session-s1.scope"),
            systemctl: systemctl.path(percentEncoded: false),
            grace: .milliseconds(300)
        )

        #expect(await Spawn.exit(of: process) == 128 + SIGKILL)
        #expect(
            try String(contentsOfFile: calls, encoding: .utf8) == """
                --user kill --signal=SIGTERM drakkar-session-s1.scope
                --user kill --signal=SIGKILL drakkar-session-s1.scope

                """
        )
    }
}
