import DrakkarModel
import Foundation
import Testing

@Suite("How long a hook server waits for an answer")
struct HookAnswerWaitTests {
    private func wait(_ route: HookRoute, _ body: String = "{}", flow: FlowCheckCall? = nil) -> HookAnswerWait {
        HookLimits.standard.wait(for: HookRequest(route: route, agentID: "pane-1", body: Array(body.utf8), flow: flow))
    }

    private func call(_ tool: String) -> String {
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(tool)","arguments":{}}}"#
    }

    @Test func aToolCallHasTwoMinutesAndGoesOnWithoutItsCaller() {
        #expect(
            wait(.mcp, call("create_workspaces")) == HookAnswerWait(limit: .seconds(120), endsWithConnection: false)
        )
    }

    @Test func aCallOfAConnectionHasHalfAnHourAndEndsWithItsCaller() {
        #expect(wait(.mcp, call("connection_call")) == HookAnswerWait(limit: .seconds(1800), endsWithConnection: true))
    }

    @Test func aListOfToolsEndsWithItsCaller() {
        let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        #expect(wait(.mcp, list) == HookAnswerWait(limit: .seconds(120), endsWithConnection: true))
    }

    @Test func waitsWithADeadlineOfTheirOwnOutlastIt() {
        let check = FlowCheckCall(line: "tests", check: nil, limit: .seconds(60))
        #expect(wait(.flow, flow: check).limit > check.deadline)
        #expect(wait(.copy).limit > HookLimits.standard.copy)
        #expect(wait(.reports).limit > HookLimits.standard.reportWait)
    }

    @Test func onlyWhatNoOneElseNeedsEndsWithTheConnection() {
        let ending = HookRoute.allCases.filter { wait($0, call("list_workspaces")).endsWithConnection }
        #expect(Set(ending) == [.flow, .reports])
    }
}
