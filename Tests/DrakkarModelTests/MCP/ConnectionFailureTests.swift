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
        let other = failure("kex_exchange_identification: read: Connection reset by peer.\n")
        #expect(other.short == "Couldn't sign in")
        #expect(other.detail.hasSuffix("Connection reset by peer."))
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
            ConnectionCaller.agent(.project("/Users/dev/radar-reports")).label(agent: "claude") == "claude in radar-reports"
        )
        #expect(ConnectionCaller.agent(.scratch).label(agent: "claude") == "claude in Scratch")
        #expect(ConnectionCaller.automation(tools: []).label(agent: "claude") == "an automation")
    }
}
