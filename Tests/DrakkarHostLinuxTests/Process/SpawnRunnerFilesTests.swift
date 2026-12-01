import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

@Suite("The Linux host's runner with files as stdin and stdout")
struct SpawnRunnerFilesTests {
    @Test("stdin reads an open file and stdout writes one, none of it in the result; the caller keeps them")
    func stdioFiles() async throws {
        let folder = try TempFolder()
        let source = try folder.write("line one\nline two\n", to: "in.txt").path(percentEncoded: false)
        let target = folder.url.appending(path: "out.txt").path(percentEncoded: false)
        let input = open(source, O_RDONLY | O_CLOEXEC)
        let output = open(target, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        defer {
            close(input)
            close(output)
        }
        var request = ProcessRequest(executable: "/bin/sh", arguments: ["-c", "cat; echo said >&2"])
        request.inputDescriptor = input
        request.outputDescriptor = output
        request.input = Data("not this".utf8)

        let result = try await SpawnRunner().run(request)

        #expect(result.succeeded)
        #expect(result.stdout.isEmpty)
        #expect(result.stderrText == "said\n")
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "line one\nline two\n")
        // Still open: a write after the run lands after what the program wrote.
        #expect(write(output, "end\n", 4) == 4)
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "line one\nline two\nend\n")
    }
}
