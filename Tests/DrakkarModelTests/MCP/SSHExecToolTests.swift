import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarModel

@Suite("An SSH connection's exec: a command's own status is its answer, a connection that failed is an error")
struct SSHExecToolTests {
    private static func call(
        _ outcome: Result<ProcessResult, SSHExecFailure>
    ) async -> MCPToolResult {
        let responder = SSHExecTool.responder(
            connection: "prod",
            serverVersion: "1.0",
            agentIdleLimit: .seconds(1800)
        ) { _, _ in outcome }
        return await responder.call("exec", ["command": "grep -q needle app.log"])
    }

    @Test("A command that ran gives its output and status, not an error, whatever the status")
    func ownStatus() async {
        let done = await Self.call(.success(ProcessResult(status: 0, stdout: Data("up 3 days\n".utf8))))
        #expect(done == MCPToolResult(text: "up 3 days\n"))

        let none = await Self.call(.success(ProcessResult(status: 1)))
        #expect(!none.isError)
        #expect(none.text == "Exit status 1.")

        let diff = ProcessResult(status: 1, stdout: Data("< a\n> b".utf8))
        #expect(SSHExecTool.answer(to: diff) == MCPToolResult(text: "< a\n> b\nExit status 1."))

        let own255 = ProcessResult(status: 255, stderr: Data("deploy failed".utf8))
        #expect(SSHExecTool.answer(to: own255) == MCPToolResult(text: "deploy failed\nExit status 255."))
    }

    @Test(
        "An ssh that could not sign in or lost its connection is an error",
        arguments: [
            "ssh: connect to host prod.example port 22: Connection refused",
            "deploy@prod.example: Permission denied (publickey).",
            "Timeout, server prod.example not responding.",
            "Connection to prod.example closed by remote host.",
        ]
    )
    func connectionFailed(_ stderr: String) async {
        let result = await Self.call(.success(ProcessResult(status: 255, stderr: Data(stderr.utf8))))
        #expect(result.isError)
        #expect(result.text.hasPrefix("\(stderr)\nExit status 255."))
    }

    @Test("A lost connection tells the agent the command may have run only in part")
    func lostConnection() {
        let lost = ProcessResult(status: 255, stderr: Data("client_loop: send disconnect: Broken pipe\n".utf8))
        let result = SSHExecTool.answer(to: lost)
        #expect(result.isError)
        #expect(result.text.hasSuffix("Exit status 255.\n\(SSHExecTool.lostConnectionWords)"))
    }

    @Test("A command past its time or one that did not start is an error")
    func notRun() async {
        let slow = await Self.call(.failure(.timedOut(after: .seconds(600), signInSeconds: 15)))
        #expect(slow == .error("The command took longer than 600 seconds."))

        let unstarted = await Self.call(.failure(SSHExecFailure("ssh could not run: not found")))
        #expect(unstarted == .error("ssh could not run: not found"))
    }

    @Test("Output past 1 MiB keeps its end, after a line that says how much was cut")
    func longOutput() {
        let end = String(repeating: "b", count: 1 << 20)
        let output = Data("aaaaaaaaaa".utf8) + Data(end.utf8)
        let result = SSHExecTool.answer(to: ProcessResult(status: 0, stdout: output))
        #expect(result.text == "[The first 10 bytes of the output were cut.]\n" + end)

        let failed = SSHExecTool.answer(to: ProcessResult(status: 2, stdout: output))
        #expect(!failed.isError)
        #expect(failed.text.hasPrefix("[The first 10 bytes of the output were cut.]\nbbb"))
        #expect(failed.text.hasSuffix("b\nExit status 2."))
    }
}
