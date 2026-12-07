import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarServices

private typealias Fixture = TranscriptFixtures

private let transcript = URL(
    filePath: "/Users/dev/.claude/projects/-Users-dev-Projects-sundial/5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11.jsonl"
)
private let modified = Date(timeIntervalSince1970: 1_800_000_000)

private func summary(_ data: Data, messageCount: Int = 0) -> SessionSummary? {
    SessionSummaryReader.summary(
        head: data,
        tail: nil,
        messageCount: messageCount,
        transcript: transcript,
        modifiedAt: modified
    )
}

private func date(_ text: String) -> Date? {
    try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
}

@Suite("Session summary")
struct SessionSummaryTests {
    @Test("The realistic session gets its generated title, last branch and time span")
    func realisticSession() throws {
        let data = Fixture.sessionData
        let session = try #require(summary(data, messageCount: MessageCounter.count(in: data)))
        #expect(session.id == "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11")
        #expect(session.title == "Fix solar noon test")
        #expect(session.titleSource == .generated)
        #expect(session.cwd.path == "/Users/dev/Projects/sundial")
        #expect(session.branch == "fix-noon")
        #expect(session.messageCount == 18)
        #expect(!session.isHeadless)
        #expect(session.startedAt == date("2026-10-12T14:02:00.000Z"))
        #expect(session.updatedAt == date("2026-10-12T14:04:11.000Z"))
    }

    @Test("Title priority: the last rename, then the last generated title, then the first prompt")
    func titlePriority() {
        let prompt = Fixture.user("u1", "  Fix   the\nlogin  page  ")
        let generated: [String: Any] = ["type": "ai-title", "aiTitle": "Login page fix"]
        let renamed: [String: Any] = ["type": "custom-title", "customTitle": "Old name"]
        let renamedAgain: [String: Any] = ["type": "custom-title", "customTitle": "Login, take two"]

        let first = summary(Fixture.jsonl([prompt]))
        #expect(first?.title == "Fix the login page")
        #expect(first?.titleSource == .firstPrompt)
        #expect(summary(Fixture.jsonl([prompt, generated]))?.titleSource == .generated)
        let custom = summary(Fixture.jsonl([prompt, renamed, generated, renamedAgain]))
        #expect(custom?.title == "Login, take two")
        #expect(custom?.titleSource == .custom)
    }

    @Test("The first prompt skips caveats, meta records, interruptions and tool results")
    func firstPromptSkipsNoise() {
        let data = Fixture.jsonl([
            Fixture.user("m1", "<local-command-caveat>Caveat</local-command-caveat>"),
            Fixture.user("m2", [Fixture.text("[Image: source: /tmp/1.png]")], extra: ["isMeta": true]),
            Fixture.user("u1", [Fixture.text("[Request interrupted by user]")]),
            Fixture.result("u2", "t1", "output"),
            Fixture.user("u3", "<command-name>/review</command-name>\n<command-args>PR 12</command-args>"),
        ])
        #expect(summary(data)?.title == "/review PR 12")
    }

    @Test("A session with nothing to show gets a placeholder title")
    func untitled() {
        let summary = summary(Fixture.jsonl([Fixture.assistant("a1", [Fixture.text("Hi")])]))
        #expect(summary?.title == "(untitled)")
        #expect(summary?.titleSource == SessionSummary.TitleSource.none)
    }

    @Test("Head and tail: cut lines are ignored, titles and the end time come from the tail")
    func headAndTail() throws {
        var head = Fixture.jsonl([
            Fixture.user("u1", "First prompt", extra: ["timestamp": "2026-10-01T09:00:00.000Z", "gitBranch": "main"])
        ])
        head.append(Data(#"{"type":"assistant","cwd":"/elsewh"#.utf8))
        var tail = Data(#"ere","gitBranch":"cut"}"#.utf8)
        tail.append(Data("\n".utf8))
        tail.append(
            Fixture.jsonl([
                Fixture.assistant(
                    "a9",
                    [Fixture.text("Done")],
                    extra: ["timestamp": "2026-10-02T18:30:00.000Z", "gitBranch": "feature"]
                ),
                ["type": "ai-title", "aiTitle": "Generated near the end"],
            ])
        )
        let session = try #require(
            SessionSummaryReader.summary(
                head: head,
                tail: tail,
                messageCount: 640,
                transcript: transcript,
                modifiedAt: modified
            )
        )
        #expect(session.title == "Generated near the end")
        #expect(session.branch == "feature")
        #expect(session.messageCount == 640)
        #expect(session.startedAt == date("2026-10-01T09:00:00.000Z"))
        #expect(session.updatedAt == date("2026-10-02T18:30:00.000Z"))
        #expect(session.cwd.path == "/Users/dev/Projects/sundial")
    }

    @Test("A session that moved into a worktree resumes from the folder its transcript is in")
    func worktreeCwd() {
        let worktree = URL(
            filePath: "/Users/dev/.claude/projects/-Users-dev-Projects-sundial--worktrees-ws-1/s.jsonl"
        )
        let data = Fixture.jsonl([
            Fixture.user("u1", "Start in the root"),
            Fixture.user(
                "u2",
                "Continue in the worktree",
                extra: ["cwd": "/Users/dev/Projects/sundial/.worktrees/ws-1"]
            ),
        ])
        let session = SessionSummaryReader.summary(
            head: data,
            tail: nil,
            messageCount: 2,
            transcript: worktree,
            modifiedAt: modified
        )
        #expect(session?.cwd.path == "/Users/dev/Projects/sundial/.worktrees/ws-1")
        #expect(session?.id == "s")
    }

    @Test("No record with a cwd means no session")
    func noCwd() {
        #expect(summary(Data(#"{"type":"ai-title","aiTitle":"Orphan"}"#.utf8)) == nil)
        #expect(summary(Data()) == nil)
    }

    @Test(
        "SDK and print-mode sessions are headless by their entrypoint",
        arguments: [
            ("sdk-cli", true), ("sdk-ts", true), ("cli", false), ("claude-desktop", false),
        ]
    )
    func headlessEntrypoint(entrypoint: String, isHeadless: Bool) {
        let data = Fixture.jsonl([Fixture.user("u1", "Summarize the diff", extra: ["entrypoint": entrypoint])])
        #expect(summary(data)?.isHeadless == isHeadless)
    }

    @Test("Without timestamps the file date is the last update")
    func fallbackDate() {
        let data = Data(#"{"type":"user","uuid":"u1","cwd":"/p","message":{"role":"user","content":"Hi"}}"#.utf8)
        #expect(summary(data)?.updatedAt == modified)
        #expect(summary(data)?.startedAt == nil)
    }
}

@Suite("Message counter")
struct MessageCounterTests {
    @Test("Counts user and assistant records, not the same words inside strings")
    func countsRecords() {
        let data = Fixture.jsonl([
            Fixture.user("u1", #"Why does "type":"user" appear in my log?"#),
            Fixture.assistant("a1", [Fixture.text("Because of escaping.")]),
            Fixture.attachment("at1", ["type": "skill_listing"]),
            ["type": "ai-title", "aiTitle": "Escaping"],
        ])
        #expect(MessageCounter.count(in: data) == 2)
        #expect(MessageCounter.count(in: Fixture.sessionData) == 18)
    }

    @Test("Counting chunk by chunk gives the same total, with or without a final newline")
    func chunked() {
        var data = Fixture.sessionData
        data.removeLast()
        var counter = MessageCounter()
        var offset = 0
        while offset < data.count {
            counter.append(data.subdata(in: offset..<min(offset + 5, data.count)))
            offset += 5
        }
        counter.finish()
        #expect(counter.count == 18)
    }

    @Test("A counter rebuilt from the count and the cut line goes on as the first one would")
    func resumed() {
        let data = Fixture.sessionData
        // Every cut: between lines, inside a line, at both ends.
        for cut in 0...data.count {
            var first = MessageCounter()
            first.append(data.prefix(cut))
            var resumed = MessageCounter(count: first.count, pendingLine: first.pendingLine)
            resumed.append(data.dropFirst(cut))
            resumed.finish()
            #expect(resumed.count == 18, "cut at \(cut)")
        }
    }
}

@Suite("JSONL lines")
struct JSONLineSplitterTests {
    @Test("Lines split only at newlines, also across chunks")
    func splitting() {
        var splitter = JSONLineSplitter()
        #expect(
            splitter.append(Data("{\"a\":\"x\u{2028}y\"}\n{\"b\"".utf8)).map { String(bytes: $0, encoding: .utf8) } == [
                "{\"a\":\"x\u{2028}y\"}"
            ]
        )
        #expect(splitter.append(Data(":1}\n\n".utf8)).map { String(bytes: $0, encoding: .utf8) } == ["{\"b\":1}", ""])
        #expect(splitter.finish() == nil)
        _ = splitter.append(Data("tail".utf8))
        #expect(splitter.finish().flatMap { String(bytes: $0, encoding: .utf8) } == "tail")
    }

    @Test("A live session's title: the last rename, the generated title, else the first prompt without its files")
    func liveTitle() {
        let prompt = Fixture.user("u1", "@src/a.ts  Fix   the\nlogin  page  ")
        let generated: [String: Any] = ["type": "ai-title", "aiTitle": "Login page fix"]
        let renamed: [String: Any] = ["type": "custom-title", "customTitle": "Login, take two"]
        let interrupted = Fixture.user("u0", [Fixture.text("[Request interrupted by user]")])
        func title(_ records: [[String: Any]]) -> SessionTitle? {
            SessionSummaryReader.title(head: Fixture.jsonl(records), tail: nil)
        }
        #expect(title([interrupted, prompt]) == SessionTitle(text: "Fix the login page", source: .firstPrompt))
        #expect(title([prompt, generated]) == SessionTitle(text: "Login page fix", source: .generated))
        #expect(title([prompt, renamed, generated]) == SessionTitle(text: "Login, take two", source: .custom))
        #expect(title([Fixture.user("u1", "@README.md")]) == nil)
    }
}
