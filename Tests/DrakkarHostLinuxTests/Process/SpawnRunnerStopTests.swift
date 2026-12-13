import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

@Suite("The Linux host's runner stopping a program", .hangGuard)
struct SpawnRunnerStopTests {
    @Test("A group's child that outlives SIGTERM gets SIGKILL after the grace, though the program that led it ended")
    func groupChildOutlivingItsLeaderIsKilled() async throws {
        var request = ProcessRequest(
            executable: "/bin/sh",
            arguments: ["-c", #"sh -c 'trap "" TERM; echo $$; exec sleep 600 >/dev/null 2>&1' & wait"#],
            timeout: .seconds(1),
            terminationGrace: .milliseconds(300)
        )
        request.stopsProcessGroup = true
        var output = ""
        await #expect(throws: ProcessError.self) {
            for try await case .stdout(let data) in SpawnRunner().stream(request) {
                output += data.lossyUTF8
            }
        }
        let child = try #require(Int32(output.trimmingCharacters(in: .whitespacesAndNewlines)))
        let ended = await eventually { !POSIX.isRunning(child) }
        if !ended { kill(child, SIGKILL) }
        #expect(ended)
    }
}
