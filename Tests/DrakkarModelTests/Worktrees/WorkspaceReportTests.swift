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
        let text = try #require(WorkspaceReport.message([(done, nil), (failed, nil)], now: Date()))
        #expect(
            text == WorkspaceReport.lead + "\n\nWorkspace cart finished:\nCart added.\n\n"
                + "Workspace login-form ended in error:\nError: rate_limit"
        )
        #expect(WorkspaceReport.message([], now: Date()) == nil)
    }

    @Test("A report whose agent has an address says where to reply, the advice once after them all")
    func replies() {
        let cart = AgentSessionAddress(address: "uds:/tmp/cc-socks/7.sock", name: "cart-3a", tool: "SendMessage")
        let form = AgentSessionAddress(address: nil, name: "form-7c", tool: "SendMessage")
        let done = WorkspaceReport(workspace: "cart", outcome: .done, text: "Use v1 or v2?")
        let failed = WorkspaceReport(workspace: "form", outcome: .error, text: "Error: server_error")
        #expect(
            WorkspaceReport.message(
                [
                    (done, cart.map(AgentReplyWay.session)), (failed, form.map(AgentReplyWay.session)),
                    (done, .workspace("cart")),
                ],
                now: Date()
            )
                == WorkspaceReport.lead + "\n\nWorkspace cart finished:\nUse v1 or v2?\n\n"
                + "To answer or correct it, message \"uds:/tmp/cc-socks/7.sock\" (session cart-3a) with "
                + "SendMessage.\n\n"
                + "Workspace form ended in error:\nError: server_error\n\n"
                + "To answer or correct it, message \"form-7c\" with SendMessage.\n\n"
                + "Workspace cart finished:\nUse v1 or v2?\n\n"
                + "To answer or correct it, call message_workspace with workspace \"cart\".\n\n"
                + "Don't reply only to acknowledge. If you don't know what the user wants, ask them."
        )
    }

    @Test("A message says first who it is from and that it is no Allow, then how to answer")
    func messageOfAnAgent() {
        let answer = WorkspaceMessage(from: .creator, text: "Use v2.").message(replyWay: .workspace("main"))
        #expect(
            answer == "Drakkar: a message from the agent that created this workspace. \(WorkspaceMessage.noAllow)"
                + "\n\nUse v2.\n\n"
                + "To answer, call message_workspace with workspace \"main\". "
                + "Don't reply only to acknowledge. If you don't know what the user wants, ask them."
        )
        let question = WorkspaceMessage(from: .workspace("cart"), text: "v1 or v2?").message(replyWay: nil)
        #expect(question.hasPrefix("Drakkar: a message from the agent of workspace cart, which you created. "))
        #expect(question.hasSuffix("\n\nv1 or v2?"))
    }

    @Test(
        "A report no message goes on from says nothing of a reply",
        arguments: [WorkspaceReport.Outcome.limit, .interrupted, .setupFailed, .deleted]
    )
    func noReply(outcome: WorkspaceReport.Outcome) {
        let report = WorkspaceReport(workspace: "cart", outcome: outcome, text: nil)
        let now = Date()
        let plain = WorkspaceReport.message([(report, nil)], now: now)
        #expect(WorkspaceReport.message([(report, .workspace("cart"))], now: now) == plain)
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
