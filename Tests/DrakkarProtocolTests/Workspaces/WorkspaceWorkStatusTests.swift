import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// What a host tells of the work of the workspaces its agents created stays additive: a client reads what it knows.
@Suite("The work of agents' workspaces on the wire")
struct WorkspaceWorkStatusTests {
    private static let folder = URL(filePath: "/projects/app/.worktrees/form/", directoryHint: .isDirectory)

    /// `value` encoded, with each `old` text in it changed to `new`, as a newer host would word it.
    private func newer<Value: Encodable>(_ value: Value, _ old: String, _ new: String) throws -> Data {
        let text = try #require(String(bytes: try JSONEncoder().encode(value), encoding: .utf8))
        #expect(text.contains(old))
        return Data(text.replacingOccurrences(of: old, with: new).utf8)
    }

    @Test("A list with work round-trips, and one whose work a newer host words otherwise keeps its inventory")
    func listReadsWithoutUnknownWork() throws {
        let status = WorkspaceWorkStatus(workspace: Self.folder, phase: .working, holding: "pane", report: .done)
        let list = WorkspaceList(inventory: Inventory(entries: []), work: [status])
        #expect(try JSONDecoder().decode(WorkspaceList.self, from: JSONEncoder().encode(list)) == list)

        let read = try JSONDecoder().decode(WorkspaceList.self, from: newer(list, #""working""#, #""paused""#))
        #expect(read.inventory == list.inventory)
        #expect(read.work == nil)
        // From a host before the work was told.
        let older = try JSONDecoder().decode(WorkspaceList.self, from: newer(list, #""work""#, #""other""#))
        #expect(older.work == nil)
    }

    @Test("A report a newer host words otherwise reads as none")
    func reportReadsAsNoneWhenUnknown() throws {
        let reply = AgentReportReply(report: WorkspaceReport(workspace: "form", outcome: .done, text: "Built."))
        #expect(try JSONDecoder().decode(AgentReportReply.self, from: JSONEncoder().encode(reply)) == reply)
        let read = try JSONDecoder().decode(AgentReportReply.self, from: newer(reply, #""done""#, #""merged""#))
        #expect(read.report == nil)
    }
}
