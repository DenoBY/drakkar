import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarServices

@Suite("Project folder names")
struct ProjectFolderNameTests {
    // Expected values come from Claude Code's own function, run in Node.
    @Test(
        "Every character but ASCII letters and digits becomes a dash",
        arguments: [
            ("/Users/dev/Projects/apex_lap", "-Users-dev-Projects-apex-lap"),
            (
                "/Users/dev/Projects/drakkar/.claude/worktrees/ws-1",
                "-Users-dev-Projects-drakkar--claude-worktrees-ws-1"
            ),
            ("/Users/dev/section228.com/self", "-Users-dev-section228-com-self"),
            ("/Users/dev/Café 🚀/x_y.z", "-Users-dev-Caf-----x-y-z"),
        ]
    )
    func encode(path: String, expected: String) {
        #expect(ProjectFolderName.encode(path) == expected)
    }

    @Test("A name over 200 characters is cut and gets the hash of the path")
    func longPath() {
        let path = "/Users/dev/Projects/" + String(repeating: "very-long-folder-name/", count: 9) + "app"
        let expected =
            "-Users-dev-Projects-" + String(repeating: "very-long-folder-name-", count: 8) + "very-uiauh1"
        #expect(ProjectFolderName.encode(path) == expected)
        #expect(expected.count == 207)
    }
}

@Suite("Live session registry")
struct LiveSessionTests {
    @Test("Decodes a registry file as Claude Code 2.1 writes it")
    func decode() throws {
        let json =
            #"{"pid":52750,"sessionId":"d18bfb33-5942-4fb2-aef6-0e1f507a853b","cwd":"/Users/dev/Projects/sundial","#
            + #""startedAt":1791830894439,"procStart":"Mon Oct 12 18:48:11 2026","version":"2.1.296","#
            + #""peerProtocol":1,"peerFeatures":["notify_idle"],"kind":"interactive","entrypoint":"cli","#
            + #""name":"sundial-12","nameSource":"auto","status":"busy","updatedAt":1791852838163}"#
        let session = try LiveSession(json: Data(json.utf8))
        #expect(session.pid == 52750)
        #expect(session.sessionID == "d18bfb33-5942-4fb2-aef6-0e1f507a853b")
        #expect(session.cwd?.path == "/Users/dev/Projects/sundial")
        #expect(session.status == .busy)
        #expect(session.kind == .interactive)
        #expect(session.name == "sundial-12")
        #expect(session.presence.name == "sundial-12")
        #expect(session.entrypoint == "cli")
        let startedAt = try #require(session.startedAt?.timeIntervalSince1970)
        #expect(abs(startedAt - 1_791_830_894.439) < 0.001)
    }

    @Test("The time of the last status change is read; files without it have none")
    func statusUpdatedAt() throws {
        let json =
            #"{"pid":7,"sessionId":"s","status":"idle","updatedAt":1792199046583,"statusUpdatedAt":1792199040000}"#
        let session = try LiveSession(json: Data(json.utf8))
        let changed = try #require(session.statusUpdatedAt?.timeIntervalSince1970)
        #expect(abs(changed - 1_792_199_040) < 0.001)
        let old = try LiveSession(json: Data(#"{"pid":7,"sessionId":"s","status":"busy"}"#.utf8))
        #expect(old.statusUpdatedAt == nil)
    }

    @Test("A waiting background session keeps what it waits for")
    func waitingBackground() throws {
        let json = #"{"pid":7,"sessionId":"s","status":"waiting","waitingFor":"permission","kind":"bg","jobId":"k3"}"#
        let session = try LiveSession(json: Data(json.utf8))
        #expect(session.status == .waiting)
        #expect(session.waitingFor == "permission")
        #expect(session.kind == .background)
        #expect(session.jobID == "k3")
    }

    @Test("Unknown values are kept, missing ones default")
    func unknownValues() throws {
        let session = try LiveSession(json: Data(#"{"pid":7,"sessionId":"s","status":"dreaming","kind":42}"#.utf8))
        #expect(session.status == .other("dreaming"))
        #expect(session.kind == .interactive)
        #expect(session.cwd == nil)
    }

    @Test("A file without a pid or session id, or not JSON, is invalid")
    func invalid() {
        #expect(throws: SessionFileError.invalid) { try LiveSession(json: Data(#"{"sessionId":"s"}"#.utf8)) }
        #expect(throws: SessionFileError.invalid) { try LiveSession(json: Data(#"{"pid":1}"#.utf8)) }
        #expect(throws: SessionFileError.invalid) { try LiveSession(json: Data("{\"pid\":".utf8)) }
    }
}

@Suite("Rename record")
struct CustomTitleRecordTests {
    private struct Record: Decodable, Equatable {
        var type: String
        var customTitle: String
        var sessionId: String
    }

    @Test("Builds the line /rename appends, ending with a newline")
    func line() throws {
        let data = try #require(CustomTitleRecord.line(title: "  Fix   the\nlogin/page — ✓ ", sessionID: "abc"))
        let text = String(bytes: data, encoding: .utf8)
        #expect(text == #"{"customTitle":"Fix the login/page — ✓","sessionId":"abc","type":"custom-title"}"# + "\n")
        let record = try JSONDecoder().decode(Record.self, from: data)
        #expect(record == Record(type: "custom-title", customTitle: "Fix the login/page — ✓", sessionId: "abc"))
    }

    @Test("Quotes and backslashes are escaped")
    func escaping() throws {
        let data = try #require(CustomTitleRecord.line(title: #"say "hi" \ bye"#, sessionID: "abc"))
        let record = try JSONDecoder().decode(Record.self, from: data)
        #expect(record.customTitle == #"say "hi" \ bye"#)
    }

    @Test("An empty title gives no record")
    func emptyTitle() {
        #expect(CustomTitleRecord.line(title: " \n ", sessionID: "abc") == nil)
    }
}
