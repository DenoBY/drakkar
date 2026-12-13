import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

@Suite("The Linux host's runner with a script that is the program")
struct SpawnRunnerScriptTests {
    @Test("The script runs by its #! line from a 0700 file, with the arguments after it, and its file is gone after")
    func scriptAsProgram() async throws {
        let script = "#!/bin/cat\nplain text, no shell"
        var request = ProcessRequest(executable: "/bin/cat")
        request.script = script
        request.scriptIsProgram = true
        #expect(try await SpawnRunner().run(request).stdoutText == script)

        request.script = "#!/bin/sh -e\n" + #"printf '%s\n' "$0" "$1"; stat -c %a "$0"; false; echo after"#
        request.arguments = ["one"]
        let result = try await SpawnRunner().run(request)
        let lines = result.stdoutText.split(separator: "\n").map(String.init)
        #expect(result.status == 1)
        try #require(lines.count == 3)
        #expect(lines[1] == "one")
        #expect(lines[2] == "700")
        #expect(!FileManager.default.fileExists(atPath: lines[0]))
    }

    @Test("The file of a script that is the program is gone after a timeout")
    func scriptAsProgramAfterTimeout() async throws {
        var request = ProcessRequest(executable: "/bin/sh", timeout: .seconds(5))
        request.script = "#!/bin/sh\necho \"$0\"; sleep 60"
        request.scriptIsProgram = true
        var path = ""
        await #expect(throws: ProcessError.self) {
            for try await case .stdout(let data) in SpawnRunner().stream(request) {
                path += data.lossyUTF8
            }
        }
        let file = path.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!file.isEmpty)
        #expect(await eventually { !FileManager.default.fileExists(atPath: file) })
    }
}
