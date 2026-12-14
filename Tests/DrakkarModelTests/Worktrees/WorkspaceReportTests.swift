import Foundation
import Testing

@testable import DrakkarModel

@Suite("Workspace reports")
struct WorkspaceReportTests {
    @Test("Each outcome has its heading; reports go after the lead, a blank line apart")
    func message() throws {
        let done = WorkspaceReport(workspace: "cart", outcome: .done, text: "  Cart added.\n")
        let failed = WorkspaceReport(workspace: "login-form", outcome: .error, text: "Error: rate_limit")
        let setup = WorkspaceReport(workspace: "search", outcome: .setupFailed, text: "npm ERR! missing")
        let silent = WorkspaceReport(workspace: "docs", outcome: .done, text: "\n")
        #expect(done.message(now: Date()) == "Workspace cart finished:\nCart added.")
        #expect(failed.message(now: Date()) == "Workspace login-form ended in error:\nError: rate_limit")
        #expect(
            setup.message(now: Date()) == "Workspace search's setup failed; its agent did not run:\nnpm ERR! missing"
        )
        #expect(silent.text == nil)
        #expect(silent.message(now: Date()) == "Workspace docs finished, with no final message.")
        let text = try #require(WorkspaceReport.message([done, failed], now: Date()))
        #expect(
            text == WorkspaceReport.lead + "\n\nWorkspace cart finished:\nCart added.\n\n"
                + "Workspace login-form ended in error:\nError: rate_limit"
        )
        #expect(WorkspaceReport.message([], now: Date()) == nil)
    }

    @Test("A child at the usage limit says so and when it resets, if known, then its last message")
    func limit() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(3600)
        let timed = WorkspaceReport(workspace: "cart", outcome: .limit, text: "Half done.", resetsAt: reset)
        let phrase = UsageText.resetPhrase(reset, now: now)
        #expect(phrase.hasPrefix("resets at "))
        #expect(timed.message(now: now) == "Workspace cart hit the usage limit; it \(phrase):\nHalf done.")
        let untimed = WorkspaceReport(workspace: "cart", outcome: .limit, text: nil)
        #expect(untimed.message(now: Date()) == "Workspace cart hit the usage limit, with no final message.")
        #expect(WorkspaceReport.Outcome.limit.rawValue == "limit")
    }

    @Test("A long report is cut off with a note")
    func cutOff() {
        let report = WorkspaceReport(workspace: "cart", outcome: .done, text: String(repeating: "a", count: 30_000))
        #expect(report.text?.hasPrefix(String(repeating: "a", count: WorkspaceReport.maxText)) == true)
        #expect(report.text?.hasSuffix("\n[… cut off by Drakkar]") == true)
        #expect(report.text?.count == WorkspaceReport.maxText + "\n[… cut off by Drakkar]".count)
    }
}
