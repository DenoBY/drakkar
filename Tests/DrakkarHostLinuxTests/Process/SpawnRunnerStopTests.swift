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
        let folder = try TempFolder()
        let pidFile = folder.url.appending(path: "child").path(percentEncoded: false)
        var request = ProcessRequest(
            executable: "/bin/sh",
            arguments: [
                "-c", #"sh -c 'trap "" TERM; echo $$ > "$0"; exec sleep 600 >/dev/null 2>&1' "$0" & wait"#, pidFile,
            ],
            timeout: .seconds(600),
            terminationGrace: .milliseconds(300)
        )
        request.stopsProcessGroup = true
        let run = Task {
            for try await _ in SpawnRunner().stream(request) {}
        }
        #expect(await eventually { (try? String(contentsOfFile: pidFile, encoding: .utf8))?.hasSuffix("\n") == true })
        let child = try #require(
            Int32(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        )
        run.cancel()
        _ = await run.result
        let ended = await eventually { !POSIX.isRunning(child) }
        if !ended { kill(child, SIGKILL) }
        #expect(ended)
    }

    @Test("A stopped run read to its end ends once its group's child that outlives SIGTERM got SIGKILL")
    func stoppedRunEndsAfterItsGroup() async throws {
        let folder = try TempFolder()
        let pidFile = folder.url.appending(path: "child").path(percentEncoded: false)
        let stop = ProcessStop()
        var request = ProcessRequest(
            executable: "/bin/sh",
            arguments: [
                "-c", #"sh -c 'trap "" TERM; echo $$ > "$0"; exec sleep 600 >/dev/null 2>&1' "$0" & wait"#, pidFile,
            ],
            terminationGrace: .milliseconds(300)
        )
        request.stopsProcessGroup = true
        request.stop = stop
        let run = Task {
            for try await _ in SpawnRunner().stream(request) {}
        }
        #expect(await eventually { (try? String(contentsOfFile: pidFile, encoding: .utf8))?.hasSuffix("\n") == true })
        let child = try #require(
            Int32(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        )
        stop.stop()
        _ = await run.result
        let killed = await ProcessEnd.wait(for: child, upTo: .seconds(60))
        if !killed { kill(child, SIGKILL) }
        #expect(killed)
    }

    @Test("A child that left the group and writes without end does not hold the run")
    func noisyChildDoesNotHoldTheRun() async throws {
        let folder = try TempFolder()
        let pidFile = folder.url.appending(path: "child").path(percentEncoded: false)
        let script = #"setsid sh -c 'echo $$ > "$0"; while :; do echo noise; sleep 0.05; done' "$0" & exit 0"#
        let request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", script, pidFile])

        let result = try await SpawnRunner().run(request)

        #expect(result.succeeded)
        let child = try #require(
            await eventuallyRead {
                let text = try String(contentsOfFile: pidFile, encoding: .utf8)
                return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        )
        kill(child, SIGKILL)
    }
}
