import Foundation
import Testing

@testable import DrakkarModel

@Suite("Why a connection was not reached, in a few words and in full")
struct ConnectionFailureTests {
    private static let place = ConnectionFailure.SSHPlace(
        user: "j.novak",
        host: "192.0.2.10",
        port: 2222,
        key: "~/.ssh/id_rsa"
    )

    private func failure(_ stderr: String) -> ConnectionFailure {
        .ssh(stderr: stderr, place: Self.place, answerSeconds: 15)
    }

    @Test("ssh's words read as the reason the row shows")
    func sshReasons() {
        let refused = failure("j.novak@192.0.2.10: Permission denied (publickey).\r\n")
        #expect(refused.short == "Key not accepted")
        #expect(refused.detail == "Permission denied: j.novak can't sign in with ~/.ssh/id_rsa.")
        let slow = failure("ssh: connect to host 192.0.2.10 port 2222: Operation timed out\r\n")
        #expect(slow.short == "Timed out after 15 s")
        #expect(slow.detail == "Timed out: 192.0.2.10:2222 did not answer in 15 s.")
        #expect(slow.fix == "Check the host and port, and that a firewall lets this Mac through.")
        #expect(failure("Host key verification failed.\r\n").short == "Server key changed")
        #expect(failure("ssh: connect to host 192.0.2.10 port 2222: Connection refused").short == "Connection refused")
        #expect(failure("ssh: Could not resolve hostname nowhere: nodename nor servname").short == "Host not found")
        let reset = failure("kex_exchange_identification: read: Connection reset by peer.\n")
        #expect(reset.short == "Connection closed")
        #expect(reset.detail == "192.0.2.10:2222 closed the connection before j.novak signed in.")
        #expect(failure("Connection closed by 192.0.2.10 port 2222\r\n").short == "Connection closed")
        let other = failure("ssh: kex_exchange_identification: banner line contains invalid characters\n")
        #expect(other.short == "Couldn't sign in")
        #expect(other.detail.hasSuffix("banner line contains invalid characters."))
    }

    @Test("An ssh that did not start says why: not there, or another reason")
    func sshNotStarted() {
        let missing = ConnectionFailure.sshNotStarted(ProcessError.executableNotFound("ssh"))
        #expect(missing.short == "Didn't start: ssh not found")
        let refused = ConnectionFailure.sshNotStarted(ProcessError.launchFailed(executable: "ssh", reason: "EPERM"))
        #expect(refused.short == "ssh didn't start")
        #expect(refused.detail == "ssh could not run: ssh did not start: EPERM")
        #expect(missing.detail == "ssh could not run: ssh was not found or can't run.")
    }

    @Test("A command stopped at a limit past ssh's sign-in had reached its host; one within it tells nothing")
    func commandTimeOut() {
        let slow = SSHExecFailure.timedOut(after: .seconds(600), signInSeconds: 15)
        #expect(slow.description == "The command took longer than 600 seconds.")
        #expect(slow.reachedHost)
        #expect(slow.failure == nil)
        let quick = SSHExecFailure.timedOut(after: .seconds(10), signInSeconds: 15)
        #expect(!quick.reachedHost)
        #expect(quick.failure == nil)
    }

    @Test("A command that ends with 255 on its own is no failure of the connection; ssh's own 255 is")
    func sshCalls() {
        #expect(
            ConnectionFailure.sshCall(status: 1, stderr: "Permission denied", place: Self.place, answerSeconds: 15)
                == nil
        )
        #expect(
            ConnectionFailure.sshCall(status: 255, stderr: "my script failed", place: Self.place, answerSeconds: 15)
                == nil
        )
        let signIn = ConnectionFailure.sshCall(
            status: 255,
            stderr: "j.novak@192.0.2.10: Permission denied (publickey).",
            place: Self.place,
            answerSeconds: 15
        )
        #expect(signIn?.cause == .keyNotAccepted)
    }

    @Test("The few words of each cause")
    func shortWords() {
        #expect(ConnectionFailure(.notFound(program: "npx"), detail: "").short == "Didn't start: npx not found")
        #expect(ConnectionFailure(.exited(code: 1), detail: "").short == "Exited with code 1")
        #expect(ConnectionFailure(.noAnswer(seconds: 30), detail: "").short == "No answer in 30 s")
        #expect(ConnectionFailure(.needsSignIn, detail: "").short == "Needs sign-in")
        #expect(ConnectionFailure(.notMCP, detail: "").short == "Not an MCP server")
    }

    @Test("A stdio server that did not answer: its program, or how it ended")
    func stdioServerFailures() {
        let missing = ConnectionFailure.programNotFound("/opt/sk-1/server").hiding(["sk-1"])
        #expect(missing.short.hasPrefix("Didn't start: /opt/"))
        #expect(!missing.short.contains("sk-1"))
        #expect(!missing.detail.contains("sk-1"))
        #expect(ConnectionFailure.programDidNotStart("npx").detail == "npx could not start.")
        let exited = ConnectionFailure.serverStopped(code: 3, output: "boom")
        #expect(exited.cause == .exited(code: 3))
        #expect(exited.output == "boom")
        #expect(ConnectionFailure.serverStopped(code: nil, output: "").short == "Stopped")
        #expect(ConnectionFailure.serverStoppedWords(output: "") == "The server stopped before it answered.")
        #expect(ConnectionFailure.serverStoppedWords(output: "boom") == "The server stopped: boom")
    }

    @Test("A server's refusal of initialize is no MCP server; a later one is its own, in its first words")
    func refusals() {
        let initialize = ConnectionFailure.refused(method: "initialize", message: "unknown method", fix: "Check it.")
        #expect(initialize.cause == .notMCP)
        #expect(initialize.detail == "The server refused initialize: unknown method")
        #expect(initialize.fix == "Check it.")
        let call = ConnectionFailure.refused(method: "tools/call", message: "no such tool")
        #expect(call.cause == .other("The server refused tools/call"))
        #expect(call.detail == "The server refused tools/call: no such tool")
    }

    @Test("A silent server and one that asks to sign in read alike wherever they fail")
    func silenceAndSignIn() {
        let silent = ConnectionFailure.noAnswer(seconds: 30, fix: "Check it.")
        #expect(silent.cause == .noAnswer(seconds: 30))
        #expect(silent.detail == "The server did not answer within 30 s.")
        #expect(silent.fix == "Check it.")
        #expect(ConnectionFailure.needsSignIn.cause == .needsSignIn)
        #expect(ConnectionFailure.needsSignIn.fix == "Sign in to it in Settings › Connections.")
    }

    @Test("A failure after a success starts a new run of failures; one after a failure keeps its start")
    func runsOfFailures() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = ConnectionCallRecord.after(nil, at: start, failure: .keyChanged, caller: nil)
        #expect(first.failingSince == start)
        let again = ConnectionCallRecord.after(first, at: start + 60, failure: .keyChanged, caller: nil)
        #expect(again.failingSince == start)
        let through = ConnectionCallRecord.after(again, at: start + 120, failure: nil, caller: nil)
        #expect(through.failingSince == nil)
        let anew = ConnectionCallRecord.after(through, at: start + 180, failure: .keyChanged, caller: nil)
        #expect(anew.failingSince == start + 180)
    }

    @Test("Who called reads as the box names them")
    func callers() {
        #expect(
            ConnectionCaller.agent(.project("/Users/dev/radar-reports"), kind: .claude).label
                == "claude in radar-reports"
        )
        #expect(ConnectionCaller.agent(.scratch, kind: .claude).label == "claude in Scratch")
        #expect(ConnectionCaller.agent(.scratch).label == "an agent in Scratch")
        #expect(ConnectionCaller.automation(tools: []).label == "an automation")
    }

    @Test("A connection out of reach names nothing of whose it is; for Scratch, which reaches all, it is not there")
    func notYours() {
        let project = ConnectionCallTool.notYours("srv", of: .agent(.project("/Users/dev/shop")))
        #expect(project.description == "srv is not one of this project's connections: connection_list shows them.")
        let automation = ConnectionCallTool.notYours("srv", of: .automation(tools: []))
        #expect(automation.description == "srv is not turned on for this automation: connection_list shows them.")
        let scratch = ConnectionCallTool.notYours("srv", of: .agent(.scratch))
        #expect(scratch.description == "There is no connection srv here.")
    }
}
